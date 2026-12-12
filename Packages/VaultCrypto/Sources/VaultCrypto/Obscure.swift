import Foundation

/// `rclone obscure` 포맷 암복호화입니다.
///
/// 고정 키 + 16바이트 IV + AES-256-CTR, base64url 무패딩 인코딩을 사용합니다.
/// obscure는 비밀 보호 수단이 아니라 설정 파일 가리기용임을 호출자가 인지해야 합니다.
public enum RcloneObscure {
    private static let key: [UInt8] = [
        0x9C, 0x93, 0x5B, 0x48, 0x73, 0x0A, 0x55, 0x4D,
        0x6B, 0xFD, 0x7C, 0x63, 0xC8, 0x86, 0xA9, 0x2B,
        0xD3, 0x90, 0x19, 0x8E, 0xB8, 0x12, 0x8A, 0xFB,
        0xF4, 0xDE, 0x16, 0x2B, 0x8B, 0x95, 0xF6, 0x38,
    ]

    /// 평문 비밀번호를 obscure 값으로 바꿉니다. `iv`는 테스트용 고정값입니다.
    public static func obscure(_ plaintext: String, iv: [UInt8]? = nil) throws -> String {
        if let iv, iv.count != 16 { throw VaultCryptoError.invalidNonceLength }
        var generator = SystemRandomNumberGenerator()
        let resolvedIV = iv ?? (0 ..< 16).map { _ in
            UInt8.random(in: UInt8.min ... UInt8.max, using: &generator)
        }
        let cipher = applyCTR(Array(plaintext.utf8), iv: resolvedIV)
        return Base64URL.encode(resolvedIV + cipher)
    }

    /// obscure 값을 평문으로 되돌립니다.
    public static func reveal(_ obscured: String) throws -> String {
        let decoded = try Base64URL.decode(obscured)
        guard decoded.count >= 16 else { throw VaultCryptoError.invalidObscuredValue }
        let plain = applyCTR(Array(decoded[16...]), iv: Array(decoded[0 ..< 16]))
        guard let string = String(bytes: plain, encoding: .utf8) else {
            throw VaultCryptoError.invalidObscuredValue
        }
        return string
    }

    private static func applyCTR(_ input: [UInt8], iv: [UInt8]) -> [UInt8] {
        let aes = AES256(key: key)
        var output: [UInt8] = []
        output.reserveCapacity(input.count)
        var counter = iv
        var offset = 0
        while offset < input.count {
            let keystream = aes.encryptBlock(counter)
            let blockLength = min(16, input.count - offset)
            for index in 0 ..< blockLength {
                output.append(input[offset + index] ^ keystream[index])
            }
            offset += blockLength
            // 128비트 빅엔디언 카운터 증가 (Go cipher.NewCTR과 동일)
            var position = 15
            while position >= 0 {
                counter[position] &+= 1
                if counter[position] != 0 { break }
                position -= 1
            }
        }
        return output
    }
}
