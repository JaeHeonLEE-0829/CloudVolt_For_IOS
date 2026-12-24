import Foundation

/// 풀린 자료를 제자리에서 바꾸는 단계(BCJ, Delta, AES).
final class FilterSource: ByteSource {
    /// 앞에서부터 바꾼 바이트 수를 돌려준다. 나머지는 다음 자료가 붙은 뒤 다시 받는다.
    typealias Transform = (UnsafeMutablePointer<UInt8>, Int) throws -> Int
    private static let capacity = 64 * 1_024

    private let upstream: any ByteSource
    private let transform: Transform
    private let buffer = Buffer<UInt8>(count: capacity)
    private var start = 0
    private var ready = 0
    private var end = 0

    init(_ upstream: any ByteSource, transform: @escaping Transform) {
        self.upstream = upstream
        self.transform = transform
    }

    func read(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        if start == ready {
            let rest = end - ready
            buffer.base.update(from: buffer.base + ready, count: rest)
            let received = try upstream.fill(buffer.base + rest, count: buffer.count - rest)
            start = 0
            end = rest + received
            ready = try transform(buffer.base, end)
            // 끝에 남은 몇 바이트는 바꾸지 않은 그대로가 원본이다.
            if ready == 0 || received == 0 { ready = end }
        }
        let count = min(count, ready - start)
        bytes.update(from: buffer.base + start, count: count)
        start += count
        return count
    }
}

/// 다른 단계의 출력을 정해진 크기에서 끊는다(AES의 채움 바이트 제거).
final class LimitedSource: ByteSource {
    private let upstream: any ByteSource
    private var remaining: Int64

    init(_ upstream: any ByteSource, count: Int64) {
        self.upstream = upstream
        remaining = count
    }

    func read(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let received = try upstream.read(into: bytes, count: Int(min(Int64(count), remaining)))
        remaining -= Int64(received)
        return received
    }
}

enum Filters {
    static func delta(distance: Int) -> FilterSource.Transform {
        var history = [UInt8](repeating: 0, count: distance)
        var index = 0
        return { bytes, count in
            for offset in 0 ..< count {
                let value = bytes[offset] &+ history[index]
                history[index] = value
                bytes[offset] = value
                index = index + 1 == distance ? 0 : index + 1
            }
            return count
        }
    }

    static func arm() -> FilterSource.Transform {
        aligned(4) { bytes, address in
            guard bytes[3] == 0xEB else { return }
            let value = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16
            let target = value &- (address &+ 8) >> 2
            bytes[0] = UInt8(truncatingIfNeeded: target)
            bytes[1] = UInt8(truncatingIfNeeded: target >> 8)
            bytes[2] = UInt8(truncatingIfNeeded: target >> 16)
        }
    }

    static func arm64() -> FilterSource.Transform {
        aligned(4) { bytes, address in
            var value = load32(bytes)
            if value & 0xFC00_0000 == 0x9400_0000 {
                value = 0x9400_0000 | (value &- address >> 2) & 0x03FF_FFFF
                store32(value, to: bytes)
                return
            }
            // ADRP: 주소 상위 비트가 좁은 범위일 때만 바뀌어 있다.
            value &-= 0x9000_0000
            guard value & 0x9F00_0000 == 0 else { return }
            let flag: UInt32 = 1 << 20
            value &+= flag
            guard value & (1 << 24 - flag << 1) == 0 else { return }
            let page = (value & 0xFFFF_FFE0 | value >> 26) &- (address >> 9) & ~7
            value = value & 0x1F | 0x9000_0000 | page << 26
            value |= 0x00FF_FFE0 & ((page & (flag << 1 - 1)) &- flag)
            store32(value, to: bytes)
        }
    }

    static func armThumb() -> FilterSource.Transform {
        var address: UInt32 = 0
        return { bytes, count in
            var index = 0
            while index + 4 <= count {
                guard bytes[index + 1] & 0xF8 == 0xF0, bytes[index + 3] & 0xF8 == 0xF8 else {
                    index += 2
                    continue
                }
                var value = UInt32(bytes[index + 1] & 7) << 19 | UInt32(bytes[index]) << 11
                value |= UInt32(bytes[index + 3] & 7) << 8 | UInt32(bytes[index + 2])
                let target = (value << 1 &- (address &+ UInt32(index) &+ 4)) >> 1
                bytes[index + 1] = 0xF0 | UInt8(truncatingIfNeeded: target >> 19 & 7)
                bytes[index] = UInt8(truncatingIfNeeded: target >> 11)
                bytes[index + 3] = 0xF8 | UInt8(truncatingIfNeeded: target >> 8 & 7)
                bytes[index + 2] = UInt8(truncatingIfNeeded: target)
                index += 4
            }
            address &+= UInt32(index)
            return index
        }
    }

    /// x86 BCJ. 앞선 E8/E9 자리를 비트로 기억하는 7z 고유 규칙이라 원래 구조를 그대로 따른다.
    static func x86() -> FilterSource.Transform {
        let allowed: [Bool] = [true, true, true, false, true, false, false, false]
        let bitNumber = [0, 1, 2, 2, 3, 3, 3, 3]
        var mask = 0
        var address: UInt32 = 5
        func isEdge(_ byte: UInt8) -> Bool { byte == 0 || byte == 0xFF }

        return { bytes, count in
            guard count >= 5 else { return 0 }
            let limit = count - 4
            var index = 0
            var previous = -1
            while true {
                while index < limit, bytes[index] & 0xFE != 0xE8 { index += 1 }
                guard index < limit else { break }
                let gap = index - previous
                previous = index
                mask = gap > 3 ? 0 : mask << (gap - 1) & 7
                if mask != 0, !allowed[mask] || isEdge(bytes[index + 4 - bitNumber[mask]]) {
                    mask = mask << 1 & 7 | 1
                    index += 1
                    continue
                }
                guard isEdge(bytes[index + 4]) else {
                    mask = mask << 1 & 7 | 1
                    index += 1
                    continue
                }
                var source = load32(bytes + index + 1)
                var target: UInt32
                while true {
                    target = source &- (address &+ UInt32(index))
                    guard mask != 0 else { break }
                    let shift = UInt32(bitNumber[mask] * 8)
                    guard isEdge(UInt8(truncatingIfNeeded: target >> (24 - shift))) else { break }
                    source = target ^ (1 << (32 - shift) - 1)
                }
                store32(target & 0x00FF_FFFF | (target >> 24 & 1 == 1 ? 0xFF00_0000 : 0), to: bytes + index + 1)
                index += 5
            }
            let gap = index - previous
            mask = gap > 3 ? 0 : mask << (gap - 1) & 7
            address &+= UInt32(index)
            return index
        }
    }

    private static func aligned(
        _ width: Int,
        _ convert: @escaping (UnsafeMutablePointer<UInt8>, UInt32) -> Void
    ) -> FilterSource.Transform {
        var address: UInt32 = 0
        return { bytes, count in
            let end = count / width * width
            for index in stride(from: 0, to: end, by: width) {
                convert(bytes + index, address &+ UInt32(index))
            }
            address &+= UInt32(end)
            return end
        }
    }

    static func load32(_ bytes: UnsafeMutablePointer<UInt8>) -> UInt32 {
        UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
    }

    static func store32(_ value: UInt32, to bytes: UnsafeMutablePointer<UInt8>) {
        for index in 0 ..< 4 { bytes[index] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(index))) }
    }
}

/// x86 BCJ2. 본문, CALL 주소, JUMP 주소, 범위 부호의 네 입력을 합친다.
final class BCJ2Source: ByteSource {
    private var main: BufferedInput
    private var call: BufferedInput
    private var jump: BufferedInput
    private var control: BufferedInput
    private var probabilities = [UInt32](repeating: 1_024, count: 258)
    private var range: UInt32 = 0xFFFF_FFFF
    private var code: UInt32 = 0
    private var isStarted = false
    private var previous: UInt8 = 0
    private var position: UInt32 = 0
    private var pending: UInt32 = 0
    private var pendingCount = 0
    private var remaining: Int64

    init(_ inputs: [any ByteSource], unpackSize: Int64) {
        main = BufferedInput(inputs[0])
        call = BufferedInput(inputs[1])
        jump = BufferedInput(inputs[2])
        control = BufferedInput(inputs[3])
        remaining = unpackSize
    }

    func read(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let count = Int(min(Int64(count), remaining))
        guard count > 0 else { return 0 }
        if !isStarted {
            isStarted = true
            for _ in 0 ..< 5 { code = code << 8 | UInt32(control.next()) }
            try control.check()
        }
        for index in 0 ..< count {
            let isLast = remaining == Int64(index) + 1
            bytes[index] = nextByte(isLast: isLast)
            position &+= 1
        }
        for input in [main, call, jump, control] { try input.check() }
        remaining -= Int64(count)
        return count
    }

    private func nextByte(isLast: Bool) -> UInt8 {
        if pendingCount > 0 {
            let byte = UInt8(truncatingIfNeeded: pending)
            pending >>= 8
            pendingCount -= 1
            return byte
        }
        let byte = main.next()
        let isBranch = byte & 0xFE == 0xE8 || previous == 0x0F && byte & 0xF0 == 0x80
        let slot = byte == 0xE8 ? Int(previous) : byte == 0xE9 ? 256 : 257
        previous = byte
        guard isBranch, !isLast, bit(slot) else { return byte }
        var source: UInt32 = 0
        for _ in 0 ..< 4 { source = source << 8 | UInt32(byte == 0xE8 ? call.next() : jump.next()) }
        pending = source &- (position &+ 5)
        pendingCount = 4
        previous = UInt8(truncatingIfNeeded: pending >> 24)
        return byte
    }

    private func bit(_ index: Int) -> Bool {
        let probability = probabilities[index]
        let bound = (range >> 11) &* probability
        let isSet = code >= bound
        if isSet {
            range &-= bound
            code &-= bound
            probabilities[index] = probability - probability >> 5
        } else {
            range = bound
            probabilities[index] = probability + (2_048 - probability) >> 5
        }
        if range < 1 << 24 {
            range <<= 8
            code = code << 8 | UInt32(control.next())
        }
        return isSet
    }
}
