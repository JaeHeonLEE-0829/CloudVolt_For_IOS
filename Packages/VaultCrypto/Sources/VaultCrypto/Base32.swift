/// rclone filename_encoding=base32 코덱입니다. RFC 4648이 아니라
/// base32hex 알파벳(0-9, a-v) 소문자 무패딩을 사용합니다.
enum Base32 {
    private static let alphabet: [Character] = Array("0123456789abcdefghijklmnopqrstuv")

    static func encode(_ bytes: [UInt8]) -> String {
        var output = ""
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 31)])
            }
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bits)) & 31)])
        }
        return output
    }

    static func decode(_ string: String) throws -> [UInt8] {
        let remainder = string.count % 8
        guard ![1, 3, 6].contains(remainder), !string.isEmpty else {
            throw VaultCryptoError.invalidEncryptedName
        }
        var output: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for character in string {
            guard let value = alphabet.firstIndex(of: character) else {
                throw VaultCryptoError.invalidEncryptedName
            }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        // 남는 비트는 0이어야 합니다 (비정규 인코딩 거부).
        if bits > 0, buffer & ((UInt32(1) << UInt32(bits)) - 1) != 0 {
            throw VaultCryptoError.invalidEncryptedName
        }
        return output
    }
}

/// base64url 무패딩 코덱 (rclone obscure).
enum Base64URL {
    private static let alphabet: [Character] = Array(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
    )

    static func encode(_ bytes: [UInt8]) -> String {
        var output = ""
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 6 {
                bits -= 6
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 63)])
            }
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(6 - bits)) & 63)])
        }
        return output
    }

    static func decode(_ string: String) throws -> [UInt8] {
        guard string.count % 4 != 1 else { throw VaultCryptoError.invalidObscuredValue }
        var output: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for character in string {
            guard let value = alphabet.firstIndex(of: character) else {
                throw VaultCryptoError.invalidObscuredValue
            }
            buffer = (buffer << 6) | UInt32(value)
            bits += 6
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        if bits > 0, buffer & ((UInt32(1) << UInt32(bits)) - 1) != 0 {
            throw VaultCryptoError.invalidObscuredValue
        }
        return output
    }
}
