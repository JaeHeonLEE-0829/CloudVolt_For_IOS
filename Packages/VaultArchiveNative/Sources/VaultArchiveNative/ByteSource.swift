import Foundation

/// 해제 단계 하나. 다음 단계가 필요한 만큼 당겨 읽는다.
protocol ByteSource: AnyObject {
    /// 많아야 `count`바이트를 읽는다. 0이면 끝이다.
    func read(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int
}

extension ByteSource {
    /// 정확히 `count`바이트를 채운다. 모자라면 깨진 것이다.
    func readFully(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws {
        guard try fill(bytes, count: count) == count else { throw NativeArchiveError.corrupt }
    }

    /// 끝을 만날 때까지 `count`바이트를 채운다.
    func fill(_ bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        var filled = 0
        while filled < count {
            let received = try read(into: bytes + filled, count: count - filled)
            guard received > 0 else { break }
            filled += received
        }
        return filled
    }

    func readAll(count: Int) throws -> [UInt8] {
        let buffer = Buffer<UInt8>(count: count)
        try readFully(into: buffer.base, count: count)
        return Array(UnsafeBufferPointer(start: buffer.base, count: count))
    }
}

/// 0으로 채운 고정 크기 메모리. 수명은 이 객체가 갖는다.
final class Buffer<Element: FixedWidthInteger> {
    let base: UnsafeMutablePointer<Element>
    let count: Int

    init(count: Int, repeating value: Element = 0) {
        self.count = count
        base = .allocate(capacity: max(count, 1))
        base.initialize(repeating: value, count: max(count, 1))
    }

    deinit {
        base.deallocate()
    }
}

/// 압축 파일의 한 구간.
final class PackedSource: ByteSource {
    private let file: VolumeFile
    private var offset: Int64
    private var remaining: Int64

    init(file: VolumeFile, offset: Int64, length: Int64) {
        self.file = file
        self.offset = offset
        remaining = length
    }

    func read(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let received = try file.read(at: offset, into: bytes, count: Int(min(Int64(count), remaining)))
        offset += Int64(received)
        remaining -= Int64(received)
        return received
    }
}

/// 한 바이트씩 읽는 입력. 끝을 지나면 0을 주고 `failure`를 남겨, 안쪽 반복문은 던지지 않아도 된다.
struct BufferedInput {
    private static let capacity = 64 * 1_024

    private let source: any ByteSource
    private let buffer = Buffer<UInt8>(count: capacity)
    private var position = 0
    private var available = 0
    private var refilledByteCount: Int64 = 0
    private(set) var failure: (any Error)?

    init(_ source: any ByteSource) {
        self.source = source
    }

    /// 지금까지 넘겨준 바이트 수.
    var consumedByteCount: Int64 { refilledByteCount - Int64(available - position) }

    @inline(__always)
    mutating func next() -> UInt8 {
        if position == available, !refill() { return 0 }
        let byte = buffer.base[position]
        position &+= 1
        return byte
    }

    func check() throws {
        if let failure { throw failure }
    }

    @inline(never)
    private mutating func refill() -> Bool {
        guard failure == nil else { return false }
        do {
            let received = try source.read(into: buffer.base, count: Self.capacity)
            guard received > 0 else { throw NativeArchiveError.corrupt }
            position = 0
            available = received
            refilledByteCount += Int64(received)
            return true
        } catch {
            failure = error
            return false
        }
    }
}

struct CRC32 {
    private static let table: [UInt32] = (0 ..< 256).map { index in
        (0 ..< 8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xEDB8_8320 : value >> 1 }
    }

    private var state: UInt32 = 0xFFFF_FFFF

    var value: UInt32 { ~state }

    mutating func update(_ bytes: UnsafePointer<UInt8>, count: Int) {
        var state = state
        Self.table.withUnsafeBufferPointer { table in
            for index in 0 ..< count {
                state = table[Int((state ^ UInt32(bytes[index])) & 0xFF)] ^ state >> 8
            }
        }
        self.state = state
    }

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc = CRC32()
        bytes.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { crc.update(base, count: buffer.count) }
        }
        return crc.value
    }
}
