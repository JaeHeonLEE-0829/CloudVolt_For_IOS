/// 순수 Swift AES-256 블록 암호 (EME와 obscure CTR 전용 내부 구현).
struct AES256: Sendable {
    private let roundKeys: [[UInt8]]
    private static let sBox: [UInt8] = AES256.makeSBox()
    private static let inverseSBox: [UInt8] = {
        var inverse = [UInt8](repeating: 0, count: 256)
        for (index, value) in AES256.sBox.enumerated() { inverse[Int(value)] = UInt8(index) }
        return inverse
    }()

    init(key: [UInt8]) {
        precondition(key.count == 32)
        let rcon: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40]
        var words: [[UInt8]] = stride(from: 0, to: 32, by: 4).map { Array(key[$0 ..< $0 + 4]) }
        for index in 8 ..< 60 {
            var temp = words[index - 1]
            if index % 8 == 0 {
                temp = [
                    AES256.sBox[Int(temp[1])],
                    AES256.sBox[Int(temp[2])],
                    AES256.sBox[Int(temp[3])],
                    AES256.sBox[Int(temp[0])],
                ]
                temp[0] ^= rcon[index / 8 - 1]
            } else if index % 8 == 4 {
                temp = temp.map { AES256.sBox[Int($0)] }
            }
            words.append(zip(words[index - 8], temp).map { $0 ^ $1 })
        }
        roundKeys = stride(from: 0, to: 60, by: 4).map { Array(words[$0 ..< $0 + 4].joined()) }
    }

    func encryptBlock(_ block: [UInt8]) -> [UInt8] {
        precondition(block.count == 16)
        var state = zip(block, roundKeys[0]).map { $0 ^ $1 }
        for round in 1 ..< 14 {
            state = state.map { AES256.sBox[Int($0)] }
            state = AES256.shiftRows(state)
            state = AES256.mixColumns(state)
            state = zip(state, roundKeys[round]).map { $0 ^ $1 }
        }
        state = state.map { AES256.sBox[Int($0)] }
        state = AES256.shiftRows(state)
        return zip(state, roundKeys[14]).map { $0 ^ $1 }
    }

    func decryptBlock(_ block: [UInt8]) -> [UInt8] {
        precondition(block.count == 16)
        var state = zip(block, roundKeys[14]).map { $0 ^ $1 }
        for round in stride(from: 13, through: 1, by: -1) {
            state = AES256.inverseShiftRows(state)
            state = state.map { AES256.inverseSBox[Int($0)] }
            state = zip(state, roundKeys[round]).map { $0 ^ $1 }
            state = AES256.inverseMixColumns(state)
        }
        state = AES256.inverseShiftRows(state)
        state = state.map { AES256.inverseSBox[Int($0)] }
        return zip(state, roundKeys[0]).map { $0 ^ $1 }
    }

    private static func shiftRows(_ state: [UInt8]) -> [UInt8] {
        (0 ..< 16).map { index in
            let row = index % 4
            let column = index / 4
            return state[((column + row) % 4) * 4 + row]
        }
    }

    private static func inverseShiftRows(_ state: [UInt8]) -> [UInt8] {
        (0 ..< 16).map { index in
            let row = index % 4
            let column = index / 4
            return state[((column - row + 4) % 4) * 4 + row]
        }
    }

    private static func galoisMultiply(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        var result: UInt8 = 0
        var multiplicand = lhs
        var multiplier = rhs
        while multiplier != 0 {
            if multiplier & 1 != 0 { result ^= multiplicand }
            let highBit = multiplicand & 0x80
            multiplicand <<= 1
            if highBit != 0 { multiplicand ^= 0x1B }
            multiplier >>= 1
        }
        return result
    }

    private static func mixColumns(_ state: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 16)
        for column in 0 ..< 4 {
            let base = column * 4
            let values = Array(state[base ..< base + 4])
            output[base] = galoisMultiply(values[0], 2) ^ galoisMultiply(values[1], 3) ^ values[2] ^ values[3]
            output[base + 1] = values[0] ^ galoisMultiply(values[1], 2) ^ galoisMultiply(values[2], 3) ^ values[3]
            output[base + 2] = values[0] ^ values[1] ^ galoisMultiply(values[2], 2) ^ galoisMultiply(values[3], 3)
            output[base + 3] = galoisMultiply(values[0], 3) ^ values[1] ^ values[2] ^ galoisMultiply(values[3], 2)
        }
        return output
    }

    private static func inverseMixColumns(_ state: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 16)
        for column in 0 ..< 4 {
            let base = column * 4
            let values = Array(state[base ..< base + 4])
            output[base] = galoisMultiply(values[0], 14) ^ galoisMultiply(values[1], 11)
                ^ galoisMultiply(values[2], 13) ^ galoisMultiply(values[3], 9)
            output[base + 1] = galoisMultiply(values[0], 9) ^ galoisMultiply(values[1], 14)
                ^ galoisMultiply(values[2], 11) ^ galoisMultiply(values[3], 13)
            output[base + 2] = galoisMultiply(values[0], 13) ^ galoisMultiply(values[1], 9)
                ^ galoisMultiply(values[2], 14) ^ galoisMultiply(values[3], 11)
            output[base + 3] = galoisMultiply(values[0], 11) ^ galoisMultiply(values[1], 13)
                ^ galoisMultiply(values[2], 9) ^ galoisMultiply(values[3], 14)
        }
        return output
    }

    private static func makeSBox() -> [UInt8] {
        var exponent = [UInt8](repeating: 0, count: 512)
        var logarithm = [UInt8](repeating: 0, count: 256)
        var value: UInt16 = 1
        for index in 0 ..< 255 {
            exponent[index] = UInt8(value)
            logarithm[Int(value)] = UInt8(index)
            value <<= 1
            if value & 0x100 != 0 { value ^= 0x11B }
            value ^= UInt16(exponent[index])
        }
        for index in 255 ..< 512 { exponent[index] = exponent[index - 255] }
        return (0 ..< 256).map { byte in
            let inverse: UInt8 = byte == 0 ? 0 : exponent[255 - Int(logarithm[byte])]
            var result = inverse
            for shift in 1 ... 4 {
                result ^= (inverse << UInt8(shift)) | (inverse >> UInt8(8 - shift))
            }
            return result ^ 0x63
        }
    }
}
