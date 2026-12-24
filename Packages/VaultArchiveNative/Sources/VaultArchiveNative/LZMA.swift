import Foundation

/// LZMA 해독기(LZMA 명세의 표준 구조). 출력은 순환 창에 쓰고 나서 복사해 준다.
///
/// 안전: 확률 표 첨자는 비트 폭으로 묶여 표를 벗어날 수 없고, 창 첨자는 `filled` 이내의 거리만 받는다.
struct LZMADecoder {
    private enum Table {
        static let isMatch = 0
        static let isRep = 192
        static let isRepG0 = 204
        static let isRepG1 = 216
        static let isRepG2 = 228
        static let isRep0Long = 240
        static let slot = 432
        static let special = 688
        static let align = 803
        static let matchLength = 819
        static let repLength = matchLength + lengthCount
        static let literal = repLength + lengthCount
        static let lengthCount = 2 + 128 + 128 + 256
    }

    var input: BufferedInput
    private let window: Buffer<UInt8>
    private var head = 0
    private var filled = 0
    private var position = 0
    private let probabilities: Buffer<UInt16>
    private var literalContextBits = 0
    private var literalPositionMask = 0
    private var positionMask = 0
    private var range: UInt32 = 0
    private var code: UInt32 = 0
    private var state = 0
    private var rep0 = 0
    private var rep1 = 0
    private var rep2 = 0
    private var rep3 = 0
    private var pendingLength = 0
    private var isEnded = false

    /// - Parameter maxLiteralBits: lc+lp의 상한(LZMA 12, LZMA2 4).
    init(input: BufferedInput, windowSize: Int, maxLiteralBits: Int) {
        self.input = input
        window = Buffer(count: max(windowSize, 1))
        probabilities = Buffer(count: Table.literal + 0x300 << maxLiteralBits)
    }

    /// 창에 필요한 크기. 풀린 크기보다 큰 창은 쓰이지 않는다.
    static func windowSize(dictionary: Int64, unpackSize: Int64) -> Int64 {
        max(1, min(max(dictionary, 4_096), unpackSize))
    }

    var hasPendingMatch: Bool { pendingLength > 0 }

    mutating func setProperties(_ byte: UInt8, isLZMA2: Bool) throws {
        guard byte < 9 * 5 * 5 else { throw NativeArchiveError.corrupt }
        let literalContext = Int(byte) % 9
        let literalPosition = Int(byte) / 9 % 5
        guard !isLZMA2 || literalContext + literalPosition <= 4 else { throw NativeArchiveError.corrupt }
        literalContextBits = literalContext
        literalPositionMask = 1 << literalPosition - 1
        positionMask = 1 << (Int(byte) / 45) - 1
    }

    mutating func resetState() {
        probabilities.base.update(repeating: 1_024, count: probabilities.count)
        (state, rep0, rep1, rep2, rep3) = (0, 0, 0, 0, 0)
        pendingLength = 0
    }

    /// 창을 비운다. 창에 없는 거리를 가리키지 않게 이전 거리도 함께 지운다.
    mutating func resetWindow() {
        filled = 0
        position = 0
        (state, rep0, rep1, rep2, rep3) = (0, 0, 0, 0, 0)
        pendingLength = 0
    }

    mutating func startRange() throws {
        let first = input.next()
        code = 0
        for _ in 0 ..< 4 { code = code << 8 | UInt32(input.next()) }
        range = 0xFFFF_FFFF
        try input.check()
        guard first == 0 else { throw NativeArchiveError.corrupt }
    }

    /// 압축하지 않은 LZMA2 조각을 창과 `output`에 옮긴다.
    mutating func copyStored(into output: UnsafeMutablePointer<UInt8>, count: Int) throws {
        for index in 0 ..< count {
            let byte = input.next()
            put(byte)
            output[index] = byte
        }
        try input.check()
    }

    /// 정확히 `count`바이트를 푼다. 끝 표시를 먼저 만나면 깨진 것이다.
    mutating func decode(into output: UnsafeMutablePointer<UInt8>, count: Int) throws {
        var written = 0
        while written < count {
            if head == window.count { head = 0 }
            let start = head
            try decodeRun(until: min(window.count, start + count - written))
            (output + written).update(from: window.base + start, count: head - start)
            written += head - start
            try input.check()
        }
    }

    // MARK: - 창

    @inline(__always)
    private mutating func put(_ byte: UInt8) {
        if head == window.count { head = 0 }
        window.base[head] = byte
        head &+= 1
        position &+= 1
        if filled < window.count { filled &+= 1 }
    }

    /// `distance`(1부터) 전의 바이트. 호출 전에 `filled` 이내인지 확인한다.
    @inline(__always)
    private func byte(back distance: Int) -> UInt8 {
        let index = head &- distance
        return window.base[index < 0 ? index &+ window.count : index]
    }

    // MARK: - 범위 부호

    @inline(__always)
    private mutating func normalize() {
        if range < 1 << 24 {
            range <<= 8
            code = code << 8 | UInt32(input.next())
        }
    }

    @inline(__always)
    private mutating func bit(_ index: Int) -> Int {
        let probability = UInt32(probabilities.base[index])
        let bound = (range >> 11) &* probability
        if code < bound {
            range = bound
            probabilities.base[index] = UInt16(truncatingIfNeeded: probability &+ (2_048 &- probability) >> 5)
            normalize()
            return 0
        }
        range &-= bound
        code &-= bound
        probabilities.base[index] = UInt16(truncatingIfNeeded: probability &- probability >> 5)
        normalize()
        return 1
    }

    @inline(__always)
    private mutating func tree(_ base: Int, bits: Int) -> Int {
        var symbol = 1
        for _ in 0 ..< bits { symbol = symbol << 1 | bit(base &+ symbol) }
        return symbol &- 1 << bits
    }

    @inline(__always)
    private mutating func reverseTree(_ base: Int, bits: Int) -> Int {
        var symbol = 1
        var value = 0
        for shift in 0 ..< bits {
            let next = bit(base &+ symbol)
            symbol = symbol << 1 | next
            value |= next << shift
        }
        return value
    }

    private mutating func length(_ base: Int, _ positionState: Int) -> Int {
        if bit(base) == 0 { return 2 + tree(base + 2 + positionState << 3, bits: 3) }
        if bit(base + 1) == 0 { return 10 + tree(base + 130 + positionState << 3, bits: 3) }
        return 18 + tree(base + 258, bits: 8)
    }

    private mutating func distance(length: Int) -> Int {
        let slot = tree(Table.slot + min(length - 2, 3) << 6, bits: 6)
        guard slot >= 4 else { return slot }
        let directBits = slot >> 1 - 1
        let base = (2 | slot & 1) << directBits
        if slot < 14 { return base + reverseTree(Table.special + base - slot, bits: directBits) }
        var direct = 0
        for _ in 0 ..< directBits - 4 {
            range >>= 1
            let isSet = code >= range
            if isSet { code &-= range }
            direct = direct << 1 | (isSet ? 1 : 0)
            normalize()
        }
        return base + direct << 4 + reverseTree(Table.align, bits: 4)
    }

    private mutating func literal() -> UInt8 {
        let previous = filled == 0 ? 0 : Int(byte(back: 1))
        let context = (position & literalPositionMask) << literalContextBits + previous >> (8 - literalContextBits)
        let base = Table.literal + 0x300 * context
        var symbol = 1
        if state >= 7 {
            var match = Int(byte(back: rep0 + 1))
            while symbol < 0x100 {
                let matchBit = match >> 7 & 1
                match <<= 1
                let next = bit(base + (1 + matchBit) << 8 + symbol)
                symbol = symbol << 1 | next
                if next != matchBit { break }
            }
        }
        while symbol < 0x100 { symbol = symbol << 1 | bit(base &+ symbol) }
        return UInt8(truncatingIfNeeded: symbol)
    }

    // MARK: - 본체

    private mutating func decodeRun(until end: Int) throws {
        while head < end {
            if pendingLength > 0 {
                let count = min(pendingLength, end - head)
                let distance = rep0 + 1
                for _ in 0 ..< count { put(byte(back: distance)) }
                pendingLength -= count
                continue
            }
            guard !isEnded else { throw NativeArchiveError.corrupt }
            let positionState = position & positionMask
            if bit(Table.isMatch + state << 4 + positionState) == 0 {
                put(literal())
                state = state < 4 ? 0 : state < 10 ? state - 3 : state - 6
                continue
            }
            if bit(Table.isRep + state) == 0 {
                (rep3, rep2, rep1) = (rep2, rep1, rep0)
                let count = length(Table.matchLength, positionState)
                rep0 = distance(length: count)
                state = state < 7 ? 7 : 10
                if rep0 == 0xFFFF_FFFF {
                    isEnded = true
                    continue
                }
                pendingLength = count
            } else {
                decodeRepeat(positionState)
            }
            guard rep0 < filled else { throw NativeArchiveError.corrupt }
        }
    }

    private mutating func decodeRepeat(_ positionState: Int) {
        if bit(Table.isRepG0 + state) == 0 {
            if bit(Table.isRep0Long + state << 4 + positionState) == 0 {
                state = state < 7 ? 9 : 11
                pendingLength = 1
                return
            }
        } else if bit(Table.isRepG1 + state) == 0 {
            (rep0, rep1) = (rep1, rep0)
        } else if bit(Table.isRepG2 + state) == 0 {
            (rep0, rep1, rep2) = (rep2, rep0, rep1)
        } else {
            (rep0, rep1, rep2, rep3) = (rep3, rep0, rep1, rep2)
        }
        pendingLength = length(Table.repLength, positionState)
        state = state < 7 ? 8 : 11
    }
}

/// 7z의 LZMA 단계.
final class LZMASource: ByteSource {
    private var decoder: LZMADecoder
    private var remaining: Int64
    private var isStarted = false

    init(upstream: any ByteSource, properties: [UInt8], unpackSize: Int64) throws {
        guard properties.count == 5, properties[0] < 9 * 5 * 5 else { throw NativeArchiveError.corrupt }
        let windowSize = LZMADecoder.windowSize(dictionary: Self.dictionary(properties), unpackSize: unpackSize)
        decoder = LZMADecoder(
            input: BufferedInput(upstream),
            windowSize: Int(windowSize),
            maxLiteralBits: Int(properties[0]) % 9 + Int(properties[0]) / 9 % 5
        )
        try decoder.setProperties(properties[0], isLZMA2: false)
        remaining = unpackSize
    }

    static func dictionary(_ properties: [UInt8]) -> Int64 {
        properties.dropFirst().reversed().reduce(0) { $0 << 8 | Int64($1) }
    }

    func read(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        let count = Int(min(Int64(count), remaining))
        guard count > 0 else { return 0 }
        if !isStarted {
            isStarted = true
            decoder.resetState()
            try decoder.startRange()
        }
        try decoder.decode(into: bytes, count: count)
        remaining -= Int64(count)
        return count
    }
}

/// 7z의 LZMA2 단계.
final class LZMA2Source: ByteSource {
    private var decoder: LZMADecoder
    private var remaining: Int64
    private var chunkRemaining = 0
    private var isStoredChunk = false
    private var chunkEnd: Int64 = 0
    private var needsWindowReset = true
    private var needsProperties = true
    private var needsStateReset = true

    init(upstream: any ByteSource, properties: [UInt8], unpackSize: Int64) throws {
        let windowSize = try LZMADecoder.windowSize(dictionary: Self.dictionary(properties), unpackSize: unpackSize)
        decoder = LZMADecoder(input: BufferedInput(upstream), windowSize: Int(windowSize), maxLiteralBits: 4)
        remaining = unpackSize
    }

    static func dictionary(_ properties: [UInt8]) throws -> Int64 {
        guard properties.count == 1, properties[0] <= 40 else { throw NativeArchiveError.corrupt }
        return Int64(2 | properties[0] & 1) << (Int64(properties[0]) / 2 + 11)
    }

    func read(into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard count > 0, remaining > 0 else { return 0 }
        if chunkRemaining == 0 {
            guard try startChunk() else { return 0 }
        }
        let count = Int(min(Int64(min(count, chunkRemaining)), remaining))
        if isStoredChunk {
            try decoder.copyStored(into: bytes, count: count)
        } else {
            try decoder.decode(into: bytes, count: count)
        }
        chunkRemaining -= count
        remaining -= Int64(count)
        if chunkRemaining == 0, !isStoredChunk {
            guard !decoder.hasPendingMatch, decoder.input.consumedByteCount == chunkEnd else {
                throw NativeArchiveError.corrupt
            }
        }
        return count
    }

    private func startChunk() throws -> Bool {
        let control = decoder.input.next()
        try decoder.input.check()
        guard control != 0 else { return false }
        isStoredChunk = control < 0x80
        guard !isStoredChunk || control <= 2 else { throw NativeArchiveError.corrupt }
        if control == 1 || control >= 0xE0 {
            decoder.resetWindow()
            needsWindowReset = false
            needsStateReset = true
        }
        guard !needsWindowReset else { throw NativeArchiveError.corrupt }
        chunkRemaining = nextUInt16() + 1
        guard !isStoredChunk else { return true }

        chunkRemaining += Int(control & 0x1F) << 16
        let packedCount = nextUInt16() + 1
        if control >= 0xC0 {
            try decoder.setProperties(decoder.input.next(), isLZMA2: true)
            needsProperties = false
        }
        if control >= 0xA0 {
            decoder.resetState()
            needsStateReset = false
        }
        guard !needsProperties, !needsStateReset else { throw NativeArchiveError.corrupt }
        chunkEnd = decoder.input.consumedByteCount + Int64(packedCount)
        try decoder.startRange()
        return true
    }

    private func nextUInt16() -> Int {
        let high = Int(decoder.input.next())
        return high << 8 | Int(decoder.input.next())
    }
}
