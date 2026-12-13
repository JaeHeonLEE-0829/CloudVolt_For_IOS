import Foundation
import VaultCrypto

/// 매니페스트에 기록되는 파일 항목입니다. Drive ID는 담지 않습니다.
struct DecryptedBackupManifestEntry: Codable, Equatable, Sendable {
    var relativePath: String
    var destinationRelativePath: String?
    var status: String
    var plainBytes: Int64
}

private struct DecryptedBackupManifest: Codable, Equatable, Sendable {
    var createdAt: Date
    var writtenFileCount: Int
    var skippedFileCount: Int
    var failures: [DecryptedBackupFailure]
    var wasCancelled: Bool
    var entries: [DecryptedBackupManifestEntry]
}

/// 보관함 전체를 복호화해 로컬·외장 폴더에 쓰는 실행 엔진입니다.
///
/// - 파일마다 임시 파일에 복호화한 뒤 최종 이름으로 옮기므로, 취소나
///   실패가 반쯤 쓰인 파일을 최종 이름으로 남기지 않습니다.
/// - 충돌 정책은 기존 `TransferConflictPolicy`(덮어쓰기·건너뛰기·둘 다
///   유지)를 재사용합니다. "둘 다 유지"는 `이름 (2).확장자`로 바꿉니다.
/// - 목적지가 보안 범위 북마크 폴더면 호출자가 실행 동안 접근 범위를
///   유지해야 합니다(`VaultAppleAdapters`의 북마크 러너 참조).
public struct DecryptedVaultBackupEngine: Sendable {
    /// 목적지 루트에 쓰는 매니페스트 파일 이름입니다.
    public static let manifestFileName = "CloudVault-복호화백업-목록.json"

    private let writer: DecryptedBackupFileWriter
    private let freeBytesProvider: @Sendable (URL) -> Int64?

    /// - Parameter freeBytesProvider: 목적지 여유 공간 조회입니다.
    ///   `nil`을 돌려주면 공간 검사를 건너뜁니다.
    public init(
        crypt: VaultCrypt,
        sourceProvider: any DecryptedBackupCipherSourceProviding,
        freeBytesProvider: @escaping @Sendable (URL) -> Int64? = { _ in nil }
    ) {
        writer = DecryptedBackupFileWriter(crypt: crypt, sourceProvider: sourceProvider)
        self.freeBytesProvider = freeBytesProvider
    }

    /// 열거 제공자로부터 실행 계획을 만듭니다.
    public func makePlan(
        listing: any DecryptedBackupListingProviding
    ) async throws -> DecryptedVaultBackupPlan {
        try await DecryptedVaultBackupPlan.make(entries: listing.allBackupEntries())
    }

    /// 계획을 목적지 폴더에 실행합니다.
    ///
    /// 파일 하나의 실패는 전체를 멈추지 않고 결과의 `failures`에 모입니다.
    /// 취소는 `Task` 취소로 요청하며, 결과의 `wasCancelled`로 보고됩니다.
    public func run(
        plan: DecryptedVaultBackupPlan,
        destinationDirectory: URL,
        conflictPolicy: TransferConflictPolicy = .keepBoth,
        writeManifest: Bool = true,
        progress: @escaping @Sendable (DecryptedBackupProgress) async -> Void = { _ in }
    ) async throws -> DecryptedBackupResult {
        try prepareDestination(destinationDirectory)
        try checkFreeSpace(plan: plan, destination: destinationDirectory, policy: conflictPolicy)

        var state = DecryptedBackupRunState(plan: plan)
        await progress(state.progress(currentPath: nil))
        createDirectories(plan: plan, destination: destinationDirectory, state: &state)

        for entry in plan.entries where !entry.isDirectory {
            if Task.isCancelled {
                state.result.wasCancelled = true
                break
            }
            await backUpFile(
                entry: entry,
                destination: destinationDirectory,
                policy: conflictPolicy,
                state: &state,
                progress: progress
            )
            if state.result.wasCancelled {
                break
            }
        }

        if writeManifest {
            writeManifestFile(destination: destinationDirectory, state: &state)
        }
        await progress(state.progress(currentPath: nil))
        return state.result
    }

    // MARK: - 준비

    private func prepareDestination(_ destination: URL) throws {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: destination.path,
            isDirectory: &isDirectory
        )
        if exists {
            guard isDirectory.boolValue else {
                throw DecryptedBackupError.destinationNotDirectory
            }
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: destination,
                withIntermediateDirectories: true
            )
        } catch {
            throw DecryptedBackupError.destinationAccessDenied
        }
    }

    private func checkFreeSpace(
        plan: DecryptedVaultBackupPlan,
        destination: URL,
        policy: TransferConflictPolicy
    ) throws {
        // 건너뛰기 정책은 실제로 쓸 양을 미리 알 수 없어 검사를 생략합니다.
        guard policy != .skip, let available = freeBytesProvider(destination) else {
            return
        }
        guard available >= plan.totalPlainBytes else {
            throw DecryptedBackupError.insufficientFreeSpace(
                neededBytes: plan.totalPlainBytes,
                availableBytes: available
            )
        }
    }

    private func createDirectories(
        plan: DecryptedVaultBackupPlan,
        destination: URL,
        state: inout DecryptedBackupRunState
    ) {
        var directories = Set(plan.entries.filter(\.isDirectory).map(\.relativePath))
        for entry in plan.entries where !entry.isDirectory {
            let parent = entry.relativePath.split(separator: "/").dropLast()
            if !parent.isEmpty {
                directories.insert(parent.joined(separator: "/"))
            }
        }
        for relativePath in directories.sorted() {
            let url = DecryptedBackupFileWriter.destinationURL(destination: destination, relativePath: relativePath)
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                state.result.directoryCount += 1
            } catch {
                state.recordFailure(
                    relativePath: relativePath,
                    message: "폴더를 만들지 못했어요."
                )
            }
        }
    }

    // MARK: - 파일 백업

    private func backUpFile(
        entry: DecryptedBackupEntry,
        destination: URL,
        policy: TransferConflictPolicy,
        state: inout DecryptedBackupRunState,
        progress: @escaping @Sendable (DecryptedBackupProgress) async -> Void
    ) async {
        await progress(state.progress(currentPath: entry.relativePath))
        let finalRelativePath = writer.resolvedDestinationPath(
            entry: entry,
            destination: destination,
            policy: policy,
            state: state
        )
        guard let finalRelativePath else {
            state.result.skippedFileCount += 1
            state.complete(entry: entry, destinationPath: nil, status: "skipped")
            await progress(state.progress(currentPath: nil))
            return
        }
        do {
            try await writer.writeDecryptedFile(
                entry: entry,
                destination: destination,
                finalRelativePath: finalRelativePath,
                state: state,
                progress: progress
            )
            state.result.writtenFileCount += 1
            state.result.writtenBytes += entry.plainBytes
            state.complete(entry: entry, destinationPath: finalRelativePath, status: "written")
        } catch is CancellationError {
            state.result.wasCancelled = true
            state.complete(entry: entry, destinationPath: nil, status: "cancelled")
            return
        } catch {
            let message = Self.koreanMessage(for: error)
            state.recordFailure(relativePath: entry.relativePath, message: message)
            state.complete(entry: entry, destinationPath: nil, status: "failed")
        }
        await progress(state.progress(currentPath: nil))
    }

    // MARK: - 매니페스트·도우미

    private func writeManifestFile(destination: URL, state: inout DecryptedBackupRunState) {
        let manifest = DecryptedBackupManifest(
            createdAt: Date(),
            writtenFileCount: state.result.writtenFileCount,
            skippedFileCount: state.result.skippedFileCount,
            failures: state.result.failures,
            wasCancelled: state.result.wasCancelled,
            entries: state.manifestEntries
        )
        let manifestURL = DecryptedBackupFileWriter.destinationURL(
            destination: destination,
            relativePath: Self.manifestFileName
        )
        let manifestTaken = FileManager.default.fileExists(atPath: manifestURL.path)
            || state.reservedPathKeys.contains(DecryptedBackupFileWriter.pathKey(Self.manifestFileName))
        let relativePath = manifestTaken
            ? DecryptedBackupFileWriter.uniqueRelativePath(
                for: Self.manifestFileName,
                destination: destination,
                reservedPathKeys: state.reservedPathKeys
            )
            : Self.manifestFileName
        let url = DecryptedBackupFileWriter.destinationURL(destination: destination, relativePath: relativePath)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: url, options: [.atomic])
            state.result.manifestRelativePath = relativePath
        } catch {
            state.recordFailure(
                relativePath: Self.manifestFileName,
                message: "백업 목록 파일을 쓰지 못했어요."
            )
        }
    }

    private static func koreanMessage(for error: Error) -> String {
        let description = (error as? LocalizedError)?.errorDescription
        let isKorean = description?.unicodeScalars.contains {
            (0xAC00 ... 0xD7A3).contains($0.value)
        } ?? false
        if let description, isKorean {
            return description
        }
        return "파일을 백업하지 못했어요. 다시 시도해 주세요."
    }
}

/// 실행 중 누적 상태입니다.
struct DecryptedBackupRunState {
    var plan: DecryptedVaultBackupPlan
    var result = DecryptedBackupResult()
    var completedFileCount = 0
    var completedBytes: Int64 = 0
    var reservedPathKeys: Set<String> = []
    var manifestEntries: [DecryptedBackupManifestEntry] = []

    func progress(currentPath: String?) -> DecryptedBackupProgress {
        DecryptedBackupProgress(
            completedFileCount: completedFileCount,
            totalFileCount: plan.fileCount,
            completedBytes: completedBytes,
            totalBytes: plan.totalPlainBytes,
            currentRelativePath: currentPath
        )
    }

    mutating func complete(
        entry: DecryptedBackupEntry,
        destinationPath: String?,
        status: String
    ) {
        completedFileCount += 1
        completedBytes += entry.plainBytes
        if let destinationPath {
            reservedPathKeys.insert(VaultNameValidator.nameKey(destinationPath))
        }
        manifestEntries.append(
            DecryptedBackupManifestEntry(
                relativePath: entry.relativePath,
                destinationRelativePath: destinationPath,
                status: status,
                plainBytes: entry.plainBytes
            )
        )
    }

    mutating func recordFailure(relativePath: String, message: String) {
        result.failures.append(
            DecryptedBackupFailure(relativePath: relativePath, message: message)
        )
    }
}

/// 전체 복호화 백업 서비스입니다. 실행 중 취소 핸들을 보관합니다.
///
/// UI는 `plan()`으로 규모를 확인한 뒤 `run(...)`을 호출하고, 취소 버튼은
/// `cancel()`로 연결하세요. 목적지 선택·보안 범위 접근은 어댑터 몫입니다.
public actor DecryptedVaultBackupService {
    private let engine: DecryptedVaultBackupEngine
    private let listing: any DecryptedBackupListingProviding
    private var runningTask: Task<DecryptedBackupResult, Error>?

    public init(
        engine: DecryptedVaultBackupEngine,
        listing: any DecryptedBackupListingProviding
    ) {
        self.engine = engine
        self.listing = listing
    }

    public var isRunning: Bool {
        runningTask != nil
    }

    public func plan() async throws -> DecryptedVaultBackupPlan {
        try await engine.makePlan(listing: listing)
    }

    /// 계획을 새로 만들어 목적지에 실행합니다.
    public func run(
        destinationDirectory: URL,
        conflictPolicy: TransferConflictPolicy = .keepBoth,
        progress: @escaping @Sendable (DecryptedBackupProgress) async -> Void = { _ in }
    ) async throws -> DecryptedBackupResult {
        let plan = try await plan()
        return try await run(
            plan: plan,
            destinationDirectory: destinationDirectory,
            conflictPolicy: conflictPolicy,
            progress: progress
        )
    }

    /// 미리 만든 계획을 실행합니다. 이미 실행 중이면 오류를 던집니다.
    public func run(
        plan: DecryptedVaultBackupPlan,
        destinationDirectory: URL,
        conflictPolicy: TransferConflictPolicy = .keepBoth,
        progress: @escaping @Sendable (DecryptedBackupProgress) async -> Void = { _ in }
    ) async throws -> DecryptedBackupResult {
        guard runningTask == nil else {
            throw DecryptedBackupError.alreadyRunning
        }
        let engine = engine
        let task = Task {
            try await engine.run(
                plan: plan,
                destinationDirectory: destinationDirectory,
                conflictPolicy: conflictPolicy,
                progress: progress
            )
        }
        runningTask = task
        defer { runningTask = nil }
        return try await task.value
    }

    /// 진행 중인 백업을 취소합니다. 이미 쓴 파일은 그대로 남습니다.
    public func cancel() {
        runningTask?.cancel()
    }
}
