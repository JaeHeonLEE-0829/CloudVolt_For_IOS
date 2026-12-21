import Foundation
import VaultCore
import VaultMedia

/// 원본을 여러 구간으로 나눠 동시에 받습니다.
///
/// Drive는 요청마다 첫 응답에 1초 넘게 걸리고 요청 하나의 속도도 느려서, 하나씩 받으면
/// 실기기에서 초당 0.7MB밖에 나오지 않았습니다.
extension AppServiceIntegration {
    /// 동시에 받는 구간 수입니다. 구간이 4MB라 메모리는 32MB쯤 씁니다.
    private nonisolated static let parallelReadCount = 8

    /// 평문 앞부분 `byteCount`바이트를 구간으로 나눠 받습니다. `receive`에는 도착한 순서대로 넘깁니다.
    private nonisolated static func readChunks(
        provider: any MediaDataProvider,
        itemID: String,
        byteCount: Int64,
        receive: (_ offset: Int64, _ chunk: Data) async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: (Int64, Data).self) { group in
            var offsets = stride(from: 0, to: byteCount, by: Int(MediaViewerLimits.readChunkByteCount))
                .makeIterator()
            for _ in 0 ..< parallelReadCount {
                guard let offset = offsets.next() else { break }
                group.addTask {
                    try await readChunk(provider: provider, itemID: itemID, offset: offset, byteCount: byteCount)
                }
            }
            while let (offset, chunk) = try await group.next() {
                try Task.checkCancellation()
                try await receive(offset, chunk)
                if let offset = offsets.next() {
                    group.addTask {
                        try await readChunk(provider: provider, itemID: itemID, offset: offset, byteCount: byteCount)
                    }
                }
            }
        }
    }

    /// 구간 하나입니다. 덜 받으면 파일 중간이 비므로 실패로 봅니다.
    private nonisolated static func readChunk(
        provider: any MediaDataProvider,
        itemID: String,
        offset: Int64,
        byteCount: Int64
    ) async throws -> (Int64, Data) {
        try Task.checkCancellation()
        let range = offset ..< min(offset + MediaViewerLimits.readChunkByteCount, byteCount)
        let chunk = try await provider.readPlainRange(itemID: itemID, range: range)
        try Task.checkCancellation()
        guard chunk.count == range.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (offset, chunk)
    }

    /// 평문 앞부분 `byteCount`바이트를 메모리로 읽습니다.
    nonisolated static func readPlain(
        provider: any MediaDataProvider,
        itemID: String,
        byteCount: Int64
    ) async throws -> Data {
        var data = Data(count: Int(byteCount))
        try await readChunks(provider: provider, itemID: itemID, byteCount: byteCount) { offset, chunk in
            data.replaceSubrange(Int(offset) ..< Int(offset) + chunk.count, with: chunk)
        }
        return data
    }

    /// 사진 원본입니다. 작은 사진은 크기를 묻지 않고 요청 하나로 받습니다.
    nonisolated static func readImageFile(
        provider: DriveMediaDataProvider,
        item: VaultBrowserItem
    ) async throws -> Data {
        if item.size > 0, item.size <= MediaViewerLimits.readChunkByteCount {
            return try await provider.readWholeFile(itemID: item.id)
        }
        let plainSize = try await provider.plainSize(itemID: item.id)
        guard plainSize <= MediaViewerLimits.originalImageByteCount else {
            throw CocoaError(.fileReadTooLarge)
        }
        return try await readPlain(provider: provider, itemID: item.id, byteCount: plainSize)
    }

    /// 평문 전체를 `destination`에 씁니다. 끝까지 못 읽으면 실패입니다.
    nonisolated static func writePlainFile(
        provider: any MediaDataProvider,
        itemID: String,
        plainSize: Int64,
        destination: URL,
        protection: FileProtectionType = .complete,
        onProgress: @Sendable (Double) async -> Void = { _ in }
    ) async throws {
        let created = FileManager.default.createFile(
            atPath: destination.path,
            contents: nil,
            attributes: [.protectionKey: protection]
        )
        guard created else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var written: Int64 = 0
        try await readChunks(provider: provider, itemID: itemID, byteCount: plainSize) { offset, chunk in
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: chunk)
            written += Int64(chunk.count)
            await onProgress(Double(written) / Double(plainSize))
        }
    }
}
