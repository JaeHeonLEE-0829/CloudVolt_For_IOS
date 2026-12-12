/// AES-256-EME (Halevi-Rogaway, rclone이 사용하는 rfjakob/eme 변형) 내부 구현.
///
/// 주의할 점:
/// - `L` 표는 `2 * AES_K(0)`부터 시작합니다.
/// - GF(2^128) 2배 연산은 리틀엔디언 바이트 순서입니다.
/// - 두 번의 ECB 패스 모두 같은 방향(암호화면 둘 다 암호화)을 씁니다.
/// - 혼합 단계에서 첫 블록은 나머지 블록들의 xor 합으로 도출됩니다.
enum EME {
    static func encrypt(key: [UInt8], tweak: [UInt8], plaintext: [UInt8]) -> [UInt8] {
        transform(key: key, tweak: tweak, input: plaintext, encrypting: true)
    }

    static func decrypt(key: [UInt8], tweak: [UInt8], ciphertext: [UInt8]) -> [UInt8] {
        transform(key: key, tweak: tweak, input: ciphertext, encrypting: false)
    }

    private static func transform(key: [UInt8], tweak: [UInt8], input: [UInt8], encrypting: Bool) -> [UInt8] {
        precondition(key.count == 32 && tweak.count == 16 && input.count % 16 == 0 && !input.isEmpty)
        let aes = AES256(key: key)
        let blockCount = input.count / 16

        func applyCipher(_ block: [UInt8]) -> [UInt8] {
            encrypting ? aes.encryptBlock(block) : aes.decryptBlock(block)
        }
        func xor(_ lhs: [UInt8], _ rhs: [UInt8]) -> [UInt8] {
            zip(lhs, rhs).map { $0 ^ $1 }
        }

        var lTable: [[UInt8]] = []
        var currentL = aes.encryptBlock([UInt8](repeating: 0, count: 16))
        for _ in 0 ..< blockCount {
            currentL = multiplyByTwo(currentL)
            lTable.append(currentL)
        }

        var blocks = stride(from: 0, to: input.count, by: 16).map { offset in
            applyCipher(xor(Array(input[offset ..< offset + 16]), lTable[offset / 16]))
        }

        var mp = tweak
        for block in blocks { mp = xor(mp, block) }
        let mc = applyCipher(mp)
        var mix = xor(mp, mc)

        for index in 1 ..< blockCount {
            mix = multiplyByTwo(mix)
            blocks[index] = xor(blocks[index], mix)
        }
        var firstBlock = xor(mc, tweak)
        for index in 1 ..< blockCount {
            firstBlock = xor(firstBlock, blocks[index])
        }
        blocks[0] = firstBlock

        return blocks.enumerated().flatMap { index, block in
            xor(applyCipher(block), lTable[index])
        }
    }

    /// EME-32 초안의 리틀엔디언 GF(2^128) 2배 연산입니다.
    private static func multiplyByTwo(_ block: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 16)
        output[0] = block[0] << 1
        if block[15] & 0x80 != 0 { output[0] ^= 135 }
        for index in 1 ..< 16 {
            output[index] = (block[index] << 1) | (block[index - 1] >> 7)
        }
        return output
    }
}
