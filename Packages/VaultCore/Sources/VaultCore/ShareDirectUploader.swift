import DriveClient
import Foundation
import VaultCrypto

/// 공유 익스텐션이 큐에 넣은 파일을 앱을 열지 않고 바로 올립니다.
///
/// 올리지 못한 항목은 점유만 풀고 큐에 그대로 두어 앱이 이어서 올립니다.
public struct ShareDirectUploader: Sendable {
    public struct Result: Sendable {
        public var uploadedCount: Int
        public var remainingCount: Int
        /// 실제로 올린 폴더입니다. 빈 문자열은 보관함 맨 위입니다.
        public var folderPath: String
        /// 처음 난 오류입니다.
        public var error: (any Error)?
    }

    private enum Outcome {
        case uploaded
        /// 점유를 잃어 앱이 올릴 항목입니다.
        case lost
        case failed(any Error)
    }

    private static let maxConcurrentUploads = 3

    private let provider: VaultDriveFileProvider
    private let queue: ShareUploadQueue
    /// 점유를 갱신하는 간격입니다. 시험에서만 줄입니다.
    var renewInterval: Duration = .seconds(15)

    public init(provider: VaultDriveFileProvider, queue: ShareUploadQueue) {
        self.provider = provider
        self.queue = queue
    }

    /// 대상 폴더가 같고 이미 점유한 항목들을 올립니다. 취소하면 보내던 조각까지만 보내고 멈춥니다.
    public func upload(
        _ records: [SharedItemRecord],
        progress: @escaping @Sendable (Double) -> Void
    ) async -> Result {
        var result = Result(
            uploadedCount: 0,
            remainingCount: records.count,
            folderPath: VaultPath.segments(of: records.first?.targetFolderPath ?? "").joined(separator: "/"),
            error: nil
        )
        guard !records.isEmpty else {
            return result
        }
        let claims = ShareClaims(queue: queue, ids: records.map(\.id))
        await claims.renew()
        let interval = renewInterval
        let renewal = Task {
            while true {
                try await Task.sleep(for: interval)
                await claims.renew()
            }
        }
        do {
            try await uploadAll(records, claims: claims, progress: progress, result: &result)
        } catch {
            result.error = error
        }
        renewal.cancel()
        await claims.releaseAll()
        result.remainingCount = records.count - result.uploadedCount
        if Task.isCancelled, result.remainingCount > 0, result.error == nil {
            result.error = CancellationError()
        }
        return result
    }

    private func uploadAll(
        _ records: [SharedItemRecord],
        claims: ShareClaims,
        progress: @escaping @Sendable (Double) -> Void,
        result: inout Result
    ) async throws {
        var found = try await provider.folderID(path: result.folderPath)
        if found == nil {
            // 폴더가 없어졌으면 앱과 같이 파일이 갇히지 않게 맨 위에 올립니다.
            result.folderPath = ""
            found = try await provider.folderID(path: "")
        }
        guard let folderID = found else {
            throw VaultFileProviderError.vaultFolderNotFound
        }
        var names = try await provider.names(inFolderID: folderID)
        let overall = ShareUploadProgress(records: records, report: progress)
        await withTaskGroup(of: Outcome.self) { group in
            var running = 0
            var stops = false
            for record in records {
                if running == Self.maxConcurrentUploads, let outcome = await group.next() {
                    running -= 1
                    stops = Self.record(outcome, in: &result) || stops
                }
                if stops || Task.isCancelled {
                    break
                }
                let name = MoveConflictPlanner.uniqueName(for: record.fileName, existingNames: names)
                names.append(name)
                group.addTask {
                    await uploadOne(record, name: name, folderID: folderID, claims: claims, overall: overall)
                }
                running += 1
            }
            for await outcome in group {
                _ = Self.record(outcome, in: &result)
            }
        }
    }

    private func uploadOne(
        _ record: SharedItemRecord,
        name: String,
        folderID: String,
        claims: ShareClaims,
        overall: ShareUploadProgress
    ) async -> Outcome {
        do {
            let contents = try queue.stagedFileURL(for: record)
            try await claims.run(id: record.id) {
                try await provider.uploadNew(contents, name: name, folderID: folderID) {
                    overall.update(record, fraction: $0)
                }
            }
            guard try await claims.handOff(id: record.id) else {
                return .lost
            }
            overall.update(record, fraction: 1)
            return .uploaded
        } catch {
            return await claims.holds(id: record.id) ? .failed(error) : .lost
        }
    }

    /// 결과를 적고, 나머지도 똑같이 실패할 오류면 `true`를 돌려줍니다.
    private static func record(_ outcome: Outcome, in result: inout Result) -> Bool {
        switch outcome {
        case .uploaded:
            result.uploadedCount += 1
            return false
        case .lost:
            return false
        case let .failed(error):
            result.error = result.error ?? error
            return !isLimitedToOneFile(error)
        }
    }

    /// 로그인·연결·저장 공간처럼 모두에게 해당하는 오류와 파일 하나의 오류를 가릅니다.
    private static func isLimitedToOneFile(_ error: any Error) -> Bool {
        switch error {
        case let error as DriveError:
            switch error {
            case .serverError, .unexpectedStatus, .invalidResponse, .decodingFailed, .invalidRequest:
                true
            default:
                false
            }
        case is ShareQueueError, is TransferPipelineError, is VaultCryptoError, is CocoaError:
            true
        default:
            false
        }
    }
}

/// 아직 우리 것인 점유를 이어 가고, 잃은 항목의 올리기를 취소합니다.
private actor ShareClaims {
    private let queue: ShareUploadQueue
    private var held: Set<String>
    private var uploads: [String: Task<Void, any Error>] = [:]

    init(queue: ShareUploadQueue, ids: [String]) {
        self.queue = queue
        held = Set(ids)
    }

    func holds(id: String) -> Bool {
        held.contains(id)
    }

    func renew() {
        for id in held {
            renew(id: id)
        }
    }

    @discardableResult
    private func renew(id: String) -> Bool {
        guard held.contains(id) else {
            return false
        }
        if queue.renewClaim(id: id) {
            return true
        }
        held.remove(id)
        uploads[id]?.cancel()
        return false
    }

    func run(id: String, operation: @escaping @Sendable () async throws -> Void) async throws {
        guard renew(id: id) else {
            throw CancellationError()
        }
        let task = Task { try await operation() }
        uploads[id] = task
        defer { uploads[id] = nil }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// 다 올린 항목을 큐에서 지웁니다. 그새 점유를 잃었으면 앱이 쓰고 있을 수 있어 그대로 둡니다.
    func handOff(id: String) throws -> Bool {
        guard renew(id: id) else {
            return false
        }
        try queue.markHandedOff(id: id)
        held.remove(id)
        return true
    }

    func releaseAll() {
        for id in held {
            queue.releaseClaim(id: id)
        }
        held.removeAll()
    }
}

/// 여러 파일의 진행률을 바이트 기준 하나로 합칩니다. 뒤로 가지 않습니다.
private final class ShareUploadProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Double
    private let report: @Sendable (Double) -> Void
    private var sent: [String: Double] = [:]
    private var last = 0.0

    init(records: [SharedItemRecord], report: @escaping @Sendable (Double) -> Void) {
        total = records.reduce(0) { $0 + Self.weight(of: $1) }
        self.report = report
    }

    func update(_ record: SharedItemRecord, fraction: Double) {
        // 순서가 바뀌어 전달되지 않게 잠근 채로 알립니다.
        lock.withLock {
            sent[record.id] = max(sent[record.id] ?? 0, min(fraction, 1) * Self.weight(of: record))
            let overall = min(sent.values.reduce(0, +) / total, 1)
            guard overall > last else {
                return
            }
            last = overall
            report(overall)
        }
    }

    /// 0바이트 파일만 있어도 끝까지 차도록 최소 1로 셉니다.
    private static func weight(of record: SharedItemRecord) -> Double {
        Double(max(record.byteCount, 1))
    }
}
