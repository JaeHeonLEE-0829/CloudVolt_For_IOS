// swiftlint:disable identifier_name
// Salsa20 quarter-round 표준 표기(a, b, c, d)를 그대로 사용합니다.
/// Salsa20 코어, HSalsa20, XSalsa20 스트림 (SecretBox와 scrypt 내부 구현).
enum Salsa {
    static func quarterRound(_ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        state[b] ^= (state[a] &+ state[d]).rotatedLeft(7)
        state[c] ^= (state[b] &+ state[a]).rotatedLeft(9)
        state[d] ^= (state[c] &+ state[b]).rotatedLeft(13)
        state[a] ^= (state[d] &+ state[c]).rotatedLeft(18)
    }

    static func core(_ input: [UInt32], rounds: Int, addInput: Bool) -> [UInt32] {
        precondition(input.count == 16)
        var state = input
        for _ in stride(from: 0, to: rounds, by: 2) {
            // column rounds
            quarterRound(&state, 0, 4, 8, 12)
            quarterRound(&state, 5, 9, 13, 1)
            quarterRound(&state, 10, 14, 2, 6)
            quarterRound(&state, 15, 3, 7, 11)
            // row rounds
            quarterRound(&state, 0, 1, 2, 3)
            quarterRound(&state, 5, 6, 7, 4)
            quarterRound(&state, 10, 11, 8, 9)
            quarterRound(&state, 15, 12, 13, 14)
        }
        if addInput {
            return zip(state, input).map { $0 &+ $1 }
        }
        return state
    }

    /// 지역 변수 기반 고속 코어 (scrypt BlockMix 전용, 입력 덧셈 포함).
    static func coreAddingInput(_ input: [UInt32], rounds: Int) -> [UInt32] {
        var x0 = input[0]
        var x1 = input[1]
        var x2 = input[2]
        var x3 = input[3]
        var x4 = input[4]
        var x5 = input[5]
        var x6 = input[6]
        var x7 = input[7]
        var x8 = input[8]
        var x9 = input[9]
        var x10 = input[10]
        var x11 = input[11]
        var x12 = input[12]
        var x13 = input[13]
        var x14 = input[14]
        var x15 = input[15]
        func quarter(_ a: inout UInt32, _ b: inout UInt32, _ c: inout UInt32, _ d: inout UInt32) {
            b ^= (a &+ d).rotatedLeft(7)
            c ^= (b &+ a).rotatedLeft(9)
            d ^= (c &+ b).rotatedLeft(13)
            a ^= (d &+ c).rotatedLeft(18)
        }
        for _ in stride(from: 0, to: rounds, by: 2) {
            quarter(&x0, &x4, &x8, &x12)
            quarter(&x5, &x9, &x13, &x1)
            quarter(&x10, &x14, &x2, &x6)
            quarter(&x15, &x3, &x7, &x11)
            quarter(&x0, &x1, &x2, &x3)
            quarter(&x5, &x6, &x7, &x4)
            quarter(&x10, &x11, &x8, &x9)
            quarter(&x15, &x12, &x13, &x14)
        }
        return [
            x0 &+ input[0], x1 &+ input[1], x2 &+ input[2], x3 &+ input[3],
            x4 &+ input[4], x5 &+ input[5], x6 &+ input[6], x7 &+ input[7],
            x8 &+ input[8], x9 &+ input[9], x10 &+ input[10], x11 &+ input[11],
            x12 &+ input[12], x13 &+ input[13], x14 &+ input[14], x15 &+ input[15],
        ]
    }

    static func words(from bytes: [UInt8]) -> [UInt32] {
        var words: [UInt32] = []
        words.reserveCapacity(bytes.count / 4)
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            var word = UInt32(bytes[offset])
            word |= UInt32(bytes[offset + 1]) << 8
            word |= UInt32(bytes[offset + 2]) << 16
            word |= UInt32(bytes[offset + 3]) << 24
            words.append(word)
        }
        return words
    }

    static func bytes(from words: [UInt32]) -> [UInt8] {
        words.flatMap { word in
            [UInt8(word & 0xFF), UInt8((word >> 8) & 0xFF), UInt8((word >> 16) & 0xFF), UInt8((word >> 24) & 0xFF)]
        }
    }

    private static let constants: [UInt32] = [0x6170_7865, 0x3320_646E, 0x7962_2D32, 0x6B20_6574]

    static func hsalsa20(key: [UInt8], nonce16: [UInt8]) -> [UInt8] {
        precondition(key.count == 32 && nonce16.count == 16)
        let keyWords = words(from: key)
        let nonceWords = words(from: nonce16)
        let state: [UInt32] = [
            constants[0], keyWords[0], keyWords[1], keyWords[2],
            keyWords[3], constants[1], nonceWords[0], nonceWords[1],
            nonceWords[2], nonceWords[3], constants[2], keyWords[4],
            keyWords[5], keyWords[6], keyWords[7], constants[3],
        ]
        let output = core(state, rounds: 20, addInput: false)
        let selected = [
            output[0],
            output[5],
            output[10],
            output[15],
            output[6],
            output[7],
            output[8],
            output[9],
        ]
        return bytes(from: selected)
    }

    /// XSalsa20 키스트림을 필요한 길이만큼 생성합니다.
    ///
    /// 모든 파일 내용이 이 함수를 지나므로 4블록(256바이트)씩 SIMD로 만들고,
    /// 블록마다 배열을 새로 만들지 않습니다(이슈 #12).
    static func xsalsa20Stream(key: [UInt8], nonce24: [UInt8], length: Int) -> [UInt8] {
        precondition(key.count == 32 && nonce24.count == 24)
        let keyWords = words(from: hsalsa20(key: key, nonce16: Array(nonce24[0 ..< 16])))
        let nonceWords = words(from: Array(nonce24[16 ..< 24]))
        let input: [UInt32] = [
            constants[0], keyWords[0], keyWords[1], keyWords[2],
            keyWords[3], constants[1], nonceWords[0], nonceWords[1],
            0, 0, constants[2], keyWords[4],
            keyWords[5], keyWords[6], keyWords[7], constants[3],
        ]
        let groupCount = (length + 255) / 256
        return Array(unsafeUninitializedCapacity: groupCount * 256) { buffer, initializedCount in
            let output = UnsafeMutableRawBufferPointer(buffer)
            for group in 0 ..< groupCount {
                writeFourBlocks(input: input, counter: UInt64(group) * 4, to: output, at: group * 256)
            }
            initializedCount = length
        }
    }

    /// 카운터가 이어지는 Salsa20/20 블록 4개를 한꺼번에 계산해 씁니다.
    private static func writeFourBlocks(
        input: [UInt32],
        counter: UInt64,
        to output: UnsafeMutableRawBufferPointer,
        at offset: Int
    ) {
        let counters = SIMD4<UInt64>(0, 1, 2, 3) &+ counter
        let i8 = SIMD4<UInt32>(truncatingIfNeeded: counters)
        let i9 = SIMD4<UInt32>(truncatingIfNeeded: counters &>> 32)
        var (x0, x1) = (SIMD4(repeating: input[0]), SIMD4(repeating: input[1]))
        var (x2, x3) = (SIMD4(repeating: input[2]), SIMD4(repeating: input[3]))
        var (x4, x5) = (SIMD4(repeating: input[4]), SIMD4(repeating: input[5]))
        var (x6, x7) = (SIMD4(repeating: input[6]), SIMD4(repeating: input[7]))
        var (x8, x9) = (i8, i9)
        var (x10, x11) = (SIMD4(repeating: input[10]), SIMD4(repeating: input[11]))
        var (x12, x13) = (SIMD4(repeating: input[12]), SIMD4(repeating: input[13]))
        var (x14, x15) = (SIMD4(repeating: input[14]), SIMD4(repeating: input[15]))
        for _ in 0 ..< 10 {
            quarter(&x0, &x4, &x8, &x12)
            quarter(&x5, &x9, &x13, &x1)
            quarter(&x10, &x14, &x2, &x6)
            quarter(&x15, &x3, &x7, &x11)
            quarter(&x0, &x1, &x2, &x3)
            quarter(&x5, &x6, &x7, &x4)
            quarter(&x10, &x11, &x8, &x9)
            quarter(&x15, &x12, &x13, &x14)
        }
        storeRows([x0 &+ input[0], x1 &+ input[1], x2 &+ input[2], x3 &+ input[3]], to: output, at: offset)
        storeRows([x4 &+ input[4], x5 &+ input[5], x6 &+ input[6], x7 &+ input[7]], to: output, at: offset + 16)
        storeRows([x8 &+ i8, x9 &+ i9, x10 &+ input[10], x11 &+ input[11]], to: output, at: offset + 32)
        storeRows([x12 &+ input[12], x13 &+ input[13], x14 &+ input[14], x15 &+ input[15]], to: output, at: offset + 48)
    }

    /// 단어별로 모인 4블록 값을 블록별로 뒤집어(4×4 전치) 씁니다.
    @inline(__always)
    private static func storeRows(
        _ words: [SIMD4<UInt32>],
        to output: UnsafeMutableRawBufferPointer,
        at offset: Int
    ) {
        for lane in 0 ..< 4 {
            let row = SIMD4(
                words[0][lane].littleEndian, words[1][lane].littleEndian,
                words[2][lane].littleEndian, words[3][lane].littleEndian
            )
            output.storeBytes(of: row, toByteOffset: offset + lane * 64, as: SIMD4<UInt32>.self)
        }
    }

    @inline(__always)
    private static func quarter(
        _ a: inout SIMD4<UInt32>,
        _ b: inout SIMD4<UInt32>,
        _ c: inout SIMD4<UInt32>,
        _ d: inout SIMD4<UInt32>
    ) {
        b ^= rotated(a &+ d, 7)
        c ^= rotated(b &+ a, 9)
        d ^= rotated(c &+ b, 13)
        a ^= rotated(d &+ c, 18)
    }

    @inline(__always)
    private static func rotated(_ value: SIMD4<UInt32>, _ amount: UInt32) -> SIMD4<UInt32> {
        (value &<< SIMD4(repeating: amount)) | (value &>> SIMD4(repeating: 32 - amount))
    }
}

extension UInt32 {
    func rotatedLeft(_ amount: UInt32) -> UInt32 {
        (self << amount) | (self >> (32 - amount))
    }
}

// swiftlint:enable identifier_name
