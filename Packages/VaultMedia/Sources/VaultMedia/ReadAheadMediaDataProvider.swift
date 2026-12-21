import Foundation

/// 재생용 공급자입니다. 읽는 위치 뒤의 블록을 미리, 동시에 받습니다.
///
/// Drive는 요청마다 첫 응답까지 1~2초가 걸려, 블록을 하나씩 차례로 받으면
/// 첫 장면이 늦고 중간에 끊깁니다. 썸네일은 앞뒤 몇 블록만 필요하므로
/// 이 층 없이 `BlockCachingMediaDataProvider`를 그대로 씁니다.
public struct ReadAheadMediaDataProvider: MediaDataProvider {
    /// 읽는 위치 뒤로 미리 받는 크기입니다(1MB 블록 8개).
    ///
    /// Drive는 1MB 블록 하나마다 첫 응답까지 1초 넘게 걸려, 4개(4MB)만 미리 받으면
    /// 초당 2~3MB가 한도여서 4K처럼 비트레이트가 높은 동영상(아이폰 카메라 `.mov` 등)이
    /// 재생 도중 멈춥니다. 내려받기와 같은 폭(8블록)으로 넓혀 연결을 쉬지 않게 합니다.
    static let readAheadByteCount: Int64 = 8 * 1_024 * 1_024

    private let cache: BlockCachingMediaDataProvider

    public init(cache: BlockCachingMediaDataProvider) {
        self.cache = cache
    }

    public func plainSize(itemID: String) async throws -> Int64 {
        try await cache.plainSize(itemID: itemID)
    }

    public func readPlainRange(itemID: String, range: Range<Int64>) async throws -> Data {
        try await cache.prefetch(itemID: itemID, range: range, thenAhead: Self.readAheadByteCount)
        return try await cache.readPlainRange(itemID: itemID, range: range)
    }
}
