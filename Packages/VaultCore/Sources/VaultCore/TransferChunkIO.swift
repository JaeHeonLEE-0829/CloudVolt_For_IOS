#if canImport(CryptoKit)
    import CryptoKit
#endif
import DriveClient
import Foundation

/// 오프셋 기반 청크 원본입니다. 전체를 메모리에 올리지 않습니다.
public protocol TransferChunkSource: Sendable {
    var totalBytes: Int64 { get }
    func read(offset: Int64, length: Int) async throws -> Data
}

/// 오프셋 기반 청크 대상입니다.
public protocol TransferChunkSink: Sendable {
    func write(offset: Int64, data: Data) async throws
    func finish() async throws
}

/// 전송 파이프라인 오류입니다. 메시지에 경로·파일 ID를 담지 않습니다.
public enum TransferPipelineError: Error, Equatable, Sendable, LocalizedError {
    /// 업로드 재개 지점이 64KiB 평문 청크 경계가 아닙니다.
    case resumeOffsetNotAligned
    /// 오프셋이 유효 범위를 벗어났습니다.
    case invalidOffset
    /// 원본이 예상보다 짧거나 대상이 완성되지 않았습니다.
    case incompleteTransfer
    /// Drive에 저장된 내용이 보낸 내용과 다릅니다.
    case checksumMismatch

    public var errorDescription: String? {
        switch self {
        case .resumeOffsetNotAligned:
            "전송을 이어받을 위치가 올바르지 않습니다. 처음부터 다시 시도해 주세요."
        case .invalidOffset:
            "전송 위치가 올바르지 않습니다."
        case .incompleteTransfer:
            "전송이 끝나기 전에 데이터가 끊겼습니다. 다시 시도해 주세요."
        case .checksumMismatch:
            "올린 파일이 원본과 달라 휴지통으로 옮겼습니다. 다시 시도해 주세요."
        }
    }
}

/// 메모리 기반 청크 원본입니다. 주로 테스트용입니다.
public struct MemoryChunkSource: TransferChunkSource {
    public let data: Data

    public init(data: Data) {
        self.data = data
    }

    public var totalBytes: Int64 {
        Int64(data.count)
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        guard offset >= 0, length >= 0 else {
            throw TransferPipelineError.invalidOffset
        }
        guard offset < Int64(data.count), length > 0 else {
            return Data()
        }
        let start = Int(offset)
        let end = min(data.count, start + length)
        return data.subdata(in: start ..< end)
    }
}

/// 메모리 기반 청크 대상입니다. 주로 테스트용입니다.
public actor MemoryChunkSink: TransferChunkSink {
    public private(set) var data = Data()
    /// 각 `write` 호출의 바이트 수입니다.
    public private(set) var writeSizes: [Int] = []

    public init() {}

    public func write(offset: Int64, data chunk: Data) async throws {
        guard offset >= 0 else {
            throw TransferPipelineError.invalidOffset
        }
        writeSizes.append(chunk.count)
        let start = Int(offset)
        if data.count < start {
            data.append(Data(count: start - data.count))
        }
        let end = start + chunk.count
        if data.count < end {
            data.append(Data(count: end - data.count))
        }
        data.replaceSubrange(start ..< end, with: chunk)
    }

    public func finish() async throws {}
}

/// 로컬 파일 청크 원본입니다. 청크 단위로만 읽습니다.
public struct LocalFileChunkSource: TransferChunkSource {
    public let fileURL: URL
    public let totalBytes: Int64

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        totalBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        guard offset >= 0, length >= 0 else {
            throw TransferPipelineError.invalidOffset
        }
        guard length > 0, offset < totalBytes else {
            return Data()
        }
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }
}

/// 로컬 파일 청크 대상입니다. 오프셋 쓰기를 지원해 다운로드 재개가 가능합니다.
public actor LocalFileChunkSink: TransferChunkSink {
    public let fileURL: URL
    private var handle: FileHandle?

    /// - Parameter resume: `true`면 기존 파일을 유지하고, 아니면 새로 만듭니다.
    public init(fileURL: URL, resume: Bool = false) throws {
        self.fileURL = fileURL
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !resume || !FileManager.default.fileExists(atPath: fileURL.path) {
            _ = FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: fileURL)
    }

    public func write(offset: Int64, data: Data) async throws {
        guard offset >= 0 else {
            throw TransferPipelineError.invalidOffset
        }
        guard let handle else {
            throw TransferPipelineError.incompleteTransfer
        }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    public func finish() async throws {
        guard let handle else {
            return
        }
        try handle.synchronize()
        try handle.close()
        self.handle = nil
    }
}

/// Drive Range 다운로드 기반 청크 원본입니다.
public struct DriveChunkSource: TransferChunkSource {
    public let client: DriveClient
    /// Drive 파일 ID입니다. 로그·UI에 노출하지 마세요.
    public let fileID: String
    public let totalBytes: Int64

    public init(client: DriveClient, fileID: String, totalBytes: Int64) {
        self.client = client
        self.fileID = fileID
        self.totalBytes = totalBytes
    }

    public func read(offset: Int64, length: Int) async throws -> Data {
        guard offset >= 0, length >= 0 else {
            throw TransferPipelineError.invalidOffset
        }
        guard length > 0, offset < totalBytes else {
            return Data()
        }
        let clampedLength = min(Int64(length), totalBytes - offset)
        return try await client.download(fileID: fileID, offset: offset, length: clampedLength)
    }
}

/// Drive resumable 업로드 기반 청크 대상입니다.
///
/// 세션을 주지 않으면 첫 쓰기 때 시작합니다. 쓰기는 순차 오프셋이어야 하며,
/// 서버가 308로 덜 받았다고 알려 주면 받은 지점부터 다시 보냅니다.
public actor DriveResumableChunkSink: TransferChunkSink {
    private let client: DriveClient
    private let name: String
    private let parentID: String?
    private let totalBytes: Int64
    private let existingFileID: String?
    private var session: DriveResumableUploadSession?
    private var nextOffset: Int64 = 0
    #if canImport(CryptoKit)
        private var hasher = Insecure.MD5()
    #endif
    private var hashedBytes: Int64 = 0
    /// 업로드가 완료되면 생성/갱신된 파일 메타데이터입니다.
    public private(set) var completedFile: DriveFile?

    /// - Parameter received: 이어 쓸 `session`에 서버가 이미 받은 만큼입니다. 그 구간의 쓰기는 보내지 않습니다.
    public init(
        client: DriveClient,
        name: String,
        parentID: String?,
        totalBytes: Int64,
        existingFileID: String? = nil,
        session: DriveResumableUploadSession? = nil,
        received: DriveUploadChunkResult = .incomplete(receivedBytes: 0)
    ) {
        self.client = client
        self.name = name
        self.parentID = parentID
        self.totalBytes = totalBytes
        self.existingFileID = existingFileID
        self.session = session
        switch received {
        case let .completed(file):
            completedFile = file
            nextOffset = totalBytes
        case let .incomplete(receivedBytes):
            nextOffset = receivedBytes
        }
    }

    public func write(offset: Int64, data: Data) async throws {
        if offset == hashedBytes {
            #if canImport(CryptoKit)
                hasher.update(data: data)
            #endif
            hashedBytes += Int64(data.count)
        }
        var chunk = data
        var chunkOffset = offset
        if chunkOffset < nextOffset {
            // 서버가 이미 받은 구간은 잘라 냅니다.
            let alreadyReceived = nextOffset - chunkOffset
            guard alreadyReceived < Int64(chunk.count) else {
                return
            }
            chunk = chunk.subdata(in: Int(alreadyReceived) ..< chunk.count)
            chunkOffset = nextOffset
        }
        guard chunkOffset == nextOffset, chunkOffset + Int64(chunk.count) <= totalBytes, completedFile == nil else {
            throw TransferPipelineError.invalidOffset
        }
        try await send(chunk: chunk, offset: chunkOffset)
    }

    public func finish() async throws {
        try await completeUpload()
        try await verifyChecksum()
    }

    /// Drive가 계산한 MD5와 보낸 내용을 비교합니다. 다르면 방금 만든 파일을 휴지통으로 옮깁니다.
    private func verifyChecksum() async throws {
        #if canImport(CryptoKit)
            guard hashedBytes == totalBytes,
                  let file = completedFile,
                  let remote = file.md5Checksum?.lowercased()
            else {
                return
            }
            let local = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard local != remote else {
                return
            }
            if existingFileID == nil {
                _ = try? await client.trash(fileID: file.id)
            }
            throw TransferPipelineError.checksumMismatch
        #endif
    }

    private func completeUpload() async throws {
        if completedFile != nil {
            return
        }
        if session == nil {
            guard totalBytes == 0 else {
                throw TransferPipelineError.incompleteTransfer
            }
            let started = try await beginSession()
            try await apply(client.uploadChunk(session: started, data: Data(), offset: 0))
            return
        }
        guard nextOffset >= totalBytes else {
            throw TransferPipelineError.incompleteTransfer
        }
        if let session {
            try await apply(client.queryUploadStatus(session: session))
        }
        guard completedFile != nil else {
            throw TransferPipelineError.incompleteTransfer
        }
    }

    private func beginSession() async throws -> DriveResumableUploadSession {
        if let session {
            return session
        }
        let started = try await client.beginResumableUpload(
            name: name,
            parentID: parentID,
            totalSize: totalBytes,
            existingFileID: existingFileID
        )
        session = started
        return started
    }

    private func send(chunk: Data, offset: Int64) async throws {
        let activeSession = try await beginSession()
        var pending = chunk
        var pendingOffset = offset
        var attempts = 0
        while true {
            attempts += 1
            guard attempts <= 100 else {
                throw TransferPipelineError.incompleteTransfer
            }
            switch try await sendOrCheck(session: activeSession, data: pending, offset: pendingOffset) {
            case let .completed(file):
                completedFile = file
                nextOffset = totalBytes
                return
            case let .incomplete(receivedBytes):
                let chunkEnd = offset + Int64(chunk.count)
                if receivedBytes >= chunkEnd {
                    nextOffset = max(nextOffset, receivedBytes)
                    return
                }
                // 앞서 보낸 부분까지 서버에 없으면 이 세션으로는 이어 보낼 수 없습니다.
                guard receivedBytes >= offset else {
                    throw DriveError.connectionInterrupted
                }
                // 서버가 덜 받았으면 받은 지점부터 남은 부분을 다시 보냅니다.
                pending = chunk.subdata(in: Int(receivedBytes - offset) ..< chunk.count)
                pendingOffset = receivedBytes
            }
        }
    }

    /// 조각을 보냅니다. 끊기면 서버가 받은 지점을 물어, 큰 파일을 처음부터 다시 올리지 않게 합니다.
    private func sendOrCheck(
        session: DriveResumableUploadSession,
        data: Data,
        offset: Int64
    ) async throws -> DriveUploadChunkResult {
        do {
            return try await client.uploadChunk(session: session, data: data, offset: offset)
        } catch let sendError as DriveError where sendError.isRetryable {
            for seconds in [1, 2, 4, 8, 16] {
                try await Task.sleep(for: .seconds(seconds))
                do {
                    return try await client.queryUploadStatus(session: session)
                } catch let error as DriveError where error.isRetryable {
                    continue
                }
            }
            throw sendError
        }
    }

    private func apply(_ result: DriveUploadChunkResult) async throws {
        switch result {
        case let .completed(file):
            completedFile = file
            nextOffset = totalBytes
        case let .incomplete(receivedBytes):
            nextOffset = max(nextOffset, receivedBytes)
            throw TransferPipelineError.incompleteTransfer
        }
    }
}
