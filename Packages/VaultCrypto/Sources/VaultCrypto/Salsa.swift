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
    static func xsalsa20Stream(key: [UInt8], nonce24: [UInt8], length: Int) -> [UInt8] {
        precondition(key.count == 32 && nonce24.count == 24)
        let subkey = hsalsa20(key: key, nonce16: Array(nonce24[0 ..< 16]))
        let keyWords = words(from: subkey)
        let nonceWords = words(from: Array(nonce24[16 ..< 24]))
        var stream: [UInt8] = []
        stream.reserveCapacity(length)
        var counter: UInt64 = 0
        while stream.count < length {
            let state: [UInt32] = [
                constants[0], keyWords[0], keyWords[1], keyWords[2],
                keyWords[3], constants[1], nonceWords[0], nonceWords[1],
                UInt32(counter & 0xFFFF_FFFF), UInt32(counter >> 32), constants[2], keyWords[4],
                keyWords[5], keyWords[6], keyWords[7], constants[3],
            ]
            stream += bytes(from: coreAddingInput(state, rounds: 20))
            counter &+= 1
        }
        return Array(stream[0 ..< length])
    }
}

extension UInt32 {
    func rotatedLeft(_ amount: UInt32) -> UInt32 {
        (self << amount) | (self >> (32 - amount))
    }
}

// swiftlint:enable identifier_name
