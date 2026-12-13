// swiftlint:disable identifier_name
// scrypt 표준 표기(N, r, p)를 그대로 사용합니다.
/// scrypt 키 파생 (RFC 7914, rclone 파라미터 전용 내부 구현).
enum Scrypt {
    static func derive(password: [UInt8], salt: [UInt8], outputLength: Int) -> [UInt8] {
        let n = 16_384
        let r = 8
        let p = 1
        let blockSize = 128 * r
        var blocks = pbkdf2(password: password, salt: salt, length: p * blockSize)
        for index in 0 ..< p {
            let start = index * blockSize
            let mixed = romix(Array(blocks[start ..< start + blockSize]), n: n, r: r)
            blocks.replaceSubrange(start ..< start + blockSize, with: mixed)
        }
        return pbkdf2(password: password, salt: blocks, length: outputLength)
    }

    private static func pbkdf2(password: [UInt8], salt: [UInt8], length: Int) -> [UInt8] {
        var output: [UInt8] = []
        var blockIndex: UInt32 = 1
        while output.count < length {
            let indexBytes: [UInt8] = [
                UInt8((blockIndex >> 24) & 0xFF), UInt8((blockIndex >> 16) & 0xFF),
                UInt8((blockIndex >> 8) & 0xFF), UInt8(blockIndex & 0xFF),
            ]
            output += SHA256.hmac(key: password, message: salt + indexBytes)
            blockIndex &+= 1
        }
        return Array(output[0 ..< length])
    }

    private static func romix(_ block: [UInt8], n: Int, r: Int) -> [UInt8] {
        var x = Salsa.words(from: block)
        var stored: [[UInt32]] = []
        stored.reserveCapacity(n)
        for _ in 0 ..< n {
            stored.append(x)
            x = blockMix(x, r: r)
        }
        for _ in 0 ..< n {
            let index = Int(x[(2 * r - 1) * 16] & UInt32(n - 1))
            let mixed = zip(x, stored[index]).map { $0 ^ $1 }
            x = blockMix(mixed, r: r)
        }
        return Salsa.bytes(from: x)
    }

    private static func blockMix(_ block: [UInt32], r: Int) -> [UInt32] {
        var x = Array(block[(2 * r - 1) * 16 ..< 2 * r * 16])
        var output = [UInt32](repeating: 0, count: block.count)
        for index in 0 ..< 2 * r {
            let chunk = Array(block[index * 16 ..< (index + 1) * 16])
            x = Salsa.coreAddingInput(zip(x, chunk).map { $0 ^ $1 }, rounds: 8)
            let destination = index % 2 == 0 ? (index / 2) * 16 : (r + index / 2) * 16
            output.replaceSubrange(destination ..< destination + 16, with: x)
        }
        return output
    }
}

// swiftlint:enable identifier_name
