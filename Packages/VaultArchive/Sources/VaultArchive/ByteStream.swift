import Foundation

/// 큰 파일을 통째로 메모리에 올리지 않도록 조금씩 꺼내 읽는 바이트 입력.
struct ChunkedByteReader {
    private static let chunkByteCount = 64 * 1_024

    private let data: Data
    private var chunk: [UInt8] = []
    private var chunkIndex = 0
    private var nextOffset: Int
    private let transform: ((inout [UInt8]) -> Void)?

    /// - Parameter transform: 읽은 조각을 차례로 바꾸는 단계(복호화).
    init(data: Data, offset: Int = 0, transform: ((inout [UInt8]) -> Void)? = nil) {
        self.data = data
        self.transform = transform
        nextOffset = offset
    }

    /// `data`의 처음부터 센, 다음에 읽을 바이트의 위치.
    var offset: Int {
        nextOffset - chunk.count + chunkIndex
    }

    mutating func next() -> UInt8? {
        if chunkIndex == chunk.count {
            let start = data.startIndex + nextOffset
            chunk = Array(data[start ..< min(start + Self.chunkByteCount, data.endIndex)])
            chunkIndex = 0
            nextOffset += chunk.count
            if chunk.isEmpty {
                return nil
            }
            transform?(&chunk)
        }
        defer { chunkIndex += 1 }
        return chunk[chunkIndex]
    }
}

extension Data {
    /// 첫 인덱스가 0인 데이터. 파서들이 파일 오프셋을 그대로 인덱스로 쓴다.
    var zeroBased: Data {
        startIndex == 0 ? self : Data(self)
    }

    /// 구간을 1MiB씩 나눠 넘긴다.
    func forEachChunk(in range: Range<Int>, _ body: ([UInt8]) throws -> Void) rethrows {
        var offset = range.lowerBound
        while offset < range.upperBound {
            let end = Swift.min(offset + 1_024 * 1_024, range.upperBound)
            try body(Array(self[offset ..< end]))
            offset = end
        }
    }
}
