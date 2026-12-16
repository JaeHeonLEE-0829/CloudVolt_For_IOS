import DriveClient
import Foundation
import VaultCrypto

// 보관함 무결성 검사입니다(#37).
//
// rclone crypt는 64KiB 블록마다 인증 태그를 붙이므로, 블록이 풀리면 그 내용은
// 올렸을 때와 같습니다. 비교할 다른 사본이 없어 이 방법으로만 확인합니다.

/// 무결성 검사 수준입니다.
public enum IntegrityVerifyLevel: String, CaseIterable, Identifiable, Sendable {
    case size
    case quick
    case full

    public var id: String {
        rawValue
    }

    public var koreanTitle: String {
        switch self {
        case .size: "크기 검사"
        case .quick: "빠른 검사"
        case .full: "전체 검사"
        }
    }

    public var koreanDescription: String {
        switch self {
        case .size: "파일을 받지 않고, 암호화된 크기가 나올 수 있는 값인지만 봐요. 내용 손상은 못 찾아요."
        case .quick: "파일마다 처음과 마지막 블록(최대 128KB)만 받아 풀어 봐요. 가운데 손상은 못 찾아요."
        case .full: "파일을 모두 내려받아 모든 블록을 풀어 봐요. 가장 확실하지만 시간과 데이터가 많이 들어요."
        }
    }

    /// 이상이 없다고 나온 결과가 어디까지 보장하는지 알려 주는 문구입니다.
    public var koreanCoverage: String {
        switch self {
        case .size: "크기만 확인했어요. 내용이 손상됐는지는 알 수 없어요."
        case .quick: "파일의 처음과 끝만 확인했어요. 가운데가 손상됐는지는 알 수 없어요."
        case .full: "모든 블록을 풀어 확인했어요. 파일 끝이 64KB 블록 경계에 딱 맞게 잘린 경우만 알 수 없어요."
        }
    }
}

/// 검사할 파일 하나입니다. `id`는 Drive 식별자이므로 로그와 내보내기에 넣지 마세요.
public struct IntegrityVerifyFile: Equatable, Identifiable, Sendable {
    public var id: String
    public var path: String
    /// 암호화된 크기입니다. Drive가 알려 주지 않으면 `nil`입니다.
    public var cipherBytes: Int64?

    public init(id: String, path: String, cipherBytes: Int64?) {
        self.id = id
        self.path = path
        self.cipherBytes = cipherBytes
    }
}

/// 검사할 파일 목록입니다.
public struct IntegrityVerifyListing: Equatable, Sendable {
    public var files: [IntegrityVerifyFile]
    /// 이름을 풀지 못해 검사할 수 없는 항목 수입니다(폴더면 그 안은 세지 못합니다).
    public var unreadableNameCount: Int

    public init(files: [IntegrityVerifyFile] = [], unreadableNameCount: Int = 0) {
        self.files = files
        self.unreadableNameCount = unreadableNameCount
    }

    /// 검사하면서 내려받을 최대 바이트 수입니다.
    public func downloadBytes(level: IntegrityVerifyLevel) -> Int64 {
        let quickLimit = Int64(VaultCryptoModule.headerByteCount + 2 * VaultCryptoModule.cipherChunkByteCount)
        return files.reduce(0) { total, file in
            let size = file.cipherBytes ?? 0
            switch level {
            case .size: return total
            case .quick: return total + min(size, quickLimit)
            case .full: return total + size
            }
        }
    }
}

/// 파일 하나의 판정입니다.
public enum IntegrityVerifyStatus: String, CaseIterable, Sendable {
    case ok
    /// 받은 내용이 풀리지 않거나 크기가 암호화 파일일 수 없습니다.
    case damaged
    /// 연결 문제 등으로 확인하지 못했습니다. 손상이라는 뜻이 아닙니다.
    case unchecked

    public var koreanTitle: String {
        switch self {
        case .ok: "이상 없음"
        case .damaged: "손상"
        case .unchecked: "오류"
        }
    }
}

/// 파일 하나의 검사 결과입니다.
public struct IntegrityVerifyResult: Equatable, Identifiable, Sendable {
    public var id: String
    public var path: String
    public var status: IntegrityVerifyStatus
    /// 사용자에게 보여 줄 설명입니다. 식별자는 담지 않습니다.
    public var detail: String?

    public init(id: String, path: String, status: IntegrityVerifyStatus, detail: String? = nil) {
        self.id = id
        self.path = path
        self.status = status
        self.detail = detail
    }
}

/// 검사에 필요한 읽기 전용 Drive 경계입니다. 쓰는 요청은 일부러 넣지 않습니다.
public protocol IntegrityVerifySource: Sendable {
    func listChildren(ofFolderIDs folderIDs: [String]) async throws -> [DriveFile]
    func fileMetadata(id: String, fields: String) async throws -> DriveFile
    func downloadChunk(fileID: String, range: ClosedRange<Int64>?) async throws -> DriveDownloadChunk
}

extension DriveClient: IntegrityVerifySource {}

/// 확인하지 못한 이유입니다.
enum IntegrityVerifyError: Error {
    case unknownSize
    case incompleteResponse
    case changedDuringCheck

    var koreanMessage: String {
        switch self {
        case .unknownSize: "Google Drive가 크기를 알려 주지 않아 확인하지 못했어요."
        case .incompleteResponse: "파일을 끝까지 받지 못해 확인하지 못했어요. 다시 검사해 주세요."
        case .changedDuringCheck: "검사하는 동안 파일이 바뀌어 확인하지 못했어요. 다시 검사해 주세요."
        }
    }
}

/// 보관함 파일이 온전한지 읽기만 해서 검사합니다.
public struct IntegrityVerifier: Sendable {
    /// 새로 확인한 파일 수와 새로 받은 바이트 수를 알립니다.
    public typealias Progress = @Sendable (_ files: Int, _ bytes: Int64) async -> Void

    static let concurrentFiles = 4
    /// 전체 검사에서 한 번에 받는 블록 수입니다(약 4MB). 메모리는 이 크기 × 동시 파일 수로 제한됩니다.
    static let blocksPerRead: Int64 = 64

    private let source: any IntegrityVerifySource
    private let crypt: VaultCrypt

    public init(source: any IntegrityVerifySource, crypt: VaultCrypt) {
        self.source = source
        self.crypt = crypt
    }

    // MARK: - 목록

    /// 고른 폴더 안의 모든 파일(또는 고른 파일 하나)을 찾습니다.
    /// - Parameter found: 지금까지 찾은 파일 수를 알립니다.
    public func list(
        _ item: VaultBrowserItem,
        found: @Sendable (Int) async -> Void
    ) async throws -> IntegrityVerifyListing {
        guard item.isDirectory else {
            // 탐색기 항목의 크기는 평문으로 바꾼 값이라 잘못된 암호문 크기를 알 수 없습니다.
            let size = try await source.fileMetadata(id: item.id, fields: DriveClient.fileFields).size
            return IntegrityVerifyListing(files: [IntegrityVerifyFile(id: item.id, path: item.path, cipherBytes: size)])
        }
        var listing = IntegrityVerifyListing()
        var pending = [(id: item.id, path: item.path)]
        while !pending.isEmpty {
            try Task.checkCancellation()
            let batch = pending.prefix(200)
            pending.removeFirst(batch.count)
            let paths = Dictionary(batch.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
            for child in try await source.listChildren(ofFolderIDs: batch.map(\.id)) {
                guard let parentPath = child.parents?.lazy.compactMap({ paths[$0] }).first else {
                    continue
                }
                guard let name = try? crypt.decryptName(child.name) else {
                    listing.unreadableNameCount += 1
                    continue
                }
                let path = VaultPath.appending(name, to: parentPath)
                if child.isFolder {
                    pending.append((id: child.id, path: path))
                } else {
                    listing.files.append(IntegrityVerifyFile(id: child.id, path: path, cipherBytes: child.size))
                }
            }
            await found(listing.files.count)
        }
        return listing
    }

    // MARK: - 검사

    /// 파일들을 검사합니다. 취소하면 그때까지 확인한 결과만 돌려줍니다.
    public func run(
        level: IntegrityVerifyLevel,
        files: [IntegrityVerifyFile],
        progress: @escaping Progress
    ) async -> [IntegrityVerifyResult] {
        guard level != .size else {
            let results = files.map { file in
                Self.result(for: file, outcome: Result { _ = try Self.possibleSize(of: file) })
            }
            await progress(files.count, 0)
            return results
        }
        return await withTaskGroup(of: (Int, IntegrityVerifyResult?).self) { group in
            var results: [(index: Int, result: IntegrityVerifyResult)] = []
            var waiting = files.enumerated().makeIterator()
            func startNext() {
                guard !Task.isCancelled, let (index, file) = waiting.next() else {
                    return
                }
                group.addTask {
                    await (index, check(file, level: level, progress: progress))
                }
            }
            for _ in 0 ..< Self.concurrentFiles {
                startNext()
            }
            while let (index, result) = await group.next() {
                if let result {
                    results.append((index, result))
                    await progress(1, 0)
                }
                startNext()
            }
            return results.sorted { $0.index < $1.index }.map(\.result)
        }
    }

    /// 파일 하나를 검사합니다. 취소돼 끝내지 못했으면 `nil`입니다.
    private func check(
        _ file: IntegrityVerifyFile,
        level: IntegrityVerifyLevel,
        progress: Progress
    ) async -> IntegrityVerifyResult? {
        do {
            try await checkContent(of: file, level: level, progress: progress)
            return Self.result(for: file, outcome: .success(()))
        } catch {
            return Task.isCancelled || error is CancellationError
                ? nil
                : Self.result(for: file, outcome: .failure(error))
        }
    }

    private func checkContent(
        of file: IntegrityVerifyFile,
        level: IntegrityVerifyLevel,
        progress: Progress
    ) async throws {
        let size = try Self.possibleSize(of: file)
        let headerBytes = Int64(VaultCryptoModule.headerByteCount)
        let blockBytes = Int64(VaultCryptoModule.cipherChunkByteCount)
        var header = Data()
        for blocks in Self.blockRanges(blockCount: (size - headerBytes + blockBytes - 1) / blockBytes, level: level) {
            let start = blocks.lowerBound == 0 ? 0 : headerBytes + blocks.lowerBound * blockBytes
            var cipher = try await read(file, start ..< min(size, headerBytes + blocks.upperBound * blockBytes), size: size)
            await progress(0, Int64(cipher.count))
            if blocks.lowerBound == 0 {
                header = cipher.subdata(in: 0 ..< VaultCryptoModule.headerByteCount)
                cipher = cipher.subdata(in: VaultCryptoModule.headerByteCount ..< cipher.count)
            }
            do {
                try open(cipher, header: header, firstBlock: Int(blocks.lowerBound))
            } catch let damage as VaultCryptoError {
                // 검사하는 사이 새 내용으로 바뀐 파일을 손상으로 알리지 않습니다. 새로 올리면 헤더가 달라집니다.
                guard try await read(file, 0 ..< headerBytes, size: size) == header else {
                    throw IntegrityVerifyError.changedDuringCheck
                }
                throw damage
            }
        }
    }

    /// 한 번에 받을 블록 구간들입니다. 첫 구간에는 헤더가 함께 들어갑니다.
    private static func blockRanges(blockCount: Int64, level: IntegrityVerifyLevel) -> [Range<Int64>] {
        if level == .quick, blockCount > 2 {
            return [0 ..< 1, blockCount - 1 ..< blockCount]
        }
        guard blockCount > 0 else {
            return [0 ..< 0]
        }
        return stride(from: 0, to: blockCount, by: Int(blocksPerRead)).map {
            $0 ..< min($0 + blocksPerRead, blockCount)
        }
    }

    private func read(_ file: IntegrityVerifyFile, _ range: Range<Int64>, size: Int64) async throws -> Data {
        try Task.checkCancellation()
        let chunk = try await source.downloadChunk(
            fileID: file.id,
            range: range.lowerBound ... range.upperBound - 1
        )
        if let totalSize = chunk.totalSize, totalSize != size {
            throw IntegrityVerifyError.changedDuringCheck
        }
        guard chunk.data.count == range.count else {
            throw IntegrityVerifyError.incompleteResponse
        }
        return chunk.data
    }

    /// 블록을 모두 풀어 봅니다. 하나라도 풀리지 않으면 `VaultCryptoError`를 던집니다.
    private func open(_ cipher: Data, header: Data, firstBlock: Int) throws {
        var decryptor = try VaultStreamDecryptor(keys: crypt.keys, header: header, startingBlockIndex: firstBlock)
        var offset = 0
        while offset < cipher.count {
            let end = min(offset + VaultCryptoModule.cipherChunkByteCount, cipher.count)
            _ = try decryptor.decryptChunk(cipher.subdata(in: offset ..< end))
            offset = end
        }
    }

    /// rclone crypt 파일로 나올 수 있는 크기인지 확인하고 그 크기를 돌려줍니다.
    private static func possibleSize(of file: IntegrityVerifyFile) throws -> Int64 {
        guard let size = file.cipherBytes else {
            throw IntegrityVerifyError.unknownSize
        }
        _ = try VaultCrypt.plainSize(cipherSize: Int(size))
        return size
    }

    // MARK: - 판정

    /// 암호문이 잘못됐다는 오류만 손상입니다. 나머지는 모두 "확인하지 못함"입니다.
    private static func result(
        for file: IntegrityVerifyFile,
        outcome: Result<Void, any Error>
    ) -> IntegrityVerifyResult {
        func make(_ status: IntegrityVerifyStatus, _ detail: String?) -> IntegrityVerifyResult {
            IntegrityVerifyResult(id: file.id, path: file.path, status: status, detail: detail)
        }
        switch outcome {
        case .success:
            return make(.ok, nil)
        case .failure(VaultCryptoError.truncatedCiphertext):
            return make(.damaged, "암호화된 파일에서 나올 수 없는 크기예요. 중간에 잘렸을 수 있어요.")
        case .failure(VaultCryptoError.invalidHeader):
            return make(.damaged, "파일 머리 부분이 손상돼 열 수 없어요.")
        case let .failure(error) where error is VaultCryptoError:
            return make(.damaged, "내용 일부가 손상돼 풀 수 없어요.")
        case let .failure(error):
            let message = (error as? IntegrityVerifyError)?.koreanMessage ?? (error as? DriveError)?.errorDescription
            return make(.unchecked, message ?? "확인하지 못했어요. 연결을 확인하고 다시 검사해 주세요.")
        }
    }
}
