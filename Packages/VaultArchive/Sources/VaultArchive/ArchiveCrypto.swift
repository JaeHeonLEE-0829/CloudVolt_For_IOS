// WinZip AES가 정한 HMAC-SHA1, PBKDF2, AES 블록 암호화.
#if canImport(CommonCrypto)
    import CommonCrypto
    import CryptoKit

    struct HMACSHA1 {
        private var mac: HMAC<Insecure.SHA1>

        init(key: [UInt8]) {
            mac = HMAC(key: SymmetricKey(data: key))
        }

        mutating func update(_ bytes: [UInt8]) {
            mac.update(data: bytes)
        }

        func finalize() -> [UInt8] {
            Array(mac.finalize())
        }

        static func pbkdf2(password: [UInt8], salt: [UInt8], rounds: Int, byteCount: Int) -> [UInt8] {
            // 실패하면 0으로 남아 비밀번호 확인 값과 어긋난다.
            var key = [UInt8](repeating: 0, count: byteCount)
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password.map { CChar(bitPattern: $0) }, password.count,
                salt, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), UInt32(rounds),
                &key, byteCount
            )
            return key
        }
    }

    struct AESBlockEncryptor {
        private let key: [UInt8]

        /// - Parameter key: 16, 24, 32바이트 중 하나.
        init(key: [UInt8]) {
            self.key = key
        }

        /// 16바이트 블록들을 제자리에서 따로따로 암호화한다.
        func encrypt(_ blocks: inout [UInt8]) {
            let input = blocks
            var movedByteCount = 0
            let status = CCCrypt(
                CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
                key, key.count, nil,
                input, input.count,
                &blocks, input.count, &movedByteCount
            )
            precondition(status == kCCSuccess)
        }
    }
#else
    // CommonCrypto가 없는 개발 환경(Linux) 전용 폴백. 실제 앱에서는 위 경로만 실행된다.

    private func bigEndianWord(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        var word = UInt32(bytes[offset]) << 24
        word |= UInt32(bytes[offset + 1]) << 16
        word |= UInt32(bytes[offset + 2]) << 8
        word |= UInt32(bytes[offset + 3])
        return word
    }

    private func storeBigEndian(_ word: UInt32, in bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(truncatingIfNeeded: word >> 24)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: word >> 16)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: word >> 8)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: word)
    }

    private struct SHA1 {
        private var state: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
        private var pending: [UInt8] = []
        private var byteCount: UInt64 = 0

        mutating func update(_ bytes: [UInt8]) {
            byteCount += UInt64(bytes.count)
            var offset = 0
            if !pending.isEmpty {
                offset = min(64 - pending.count, bytes.count)
                pending += bytes[..<offset]
                guard pending.count == 64 else { return }
                compress(pending, at: 0)
                pending = []
            }
            while bytes.count - offset >= 64 {
                compress(bytes, at: offset)
                offset += 64
            }
            pending += bytes[offset...]
        }

        func finalize() -> [UInt8] {
            var copy = self
            let bitCount = byteCount * 8
            let zeroCount = (119 - pending.count) % 64
            var padding = [UInt8](repeating: 0, count: 1 + zeroCount + 8)
            padding[0] = 0x80
            storeBigEndian(UInt32(truncatingIfNeeded: bitCount >> 32), in: &padding, at: zeroCount + 1)
            storeBigEndian(UInt32(truncatingIfNeeded: bitCount), in: &padding, at: zeroCount + 5)
            copy.update(padding)
            var digest = [UInt8](repeating: 0, count: 20)
            for (index, word) in copy.state.enumerated() {
                storeBigEndian(word, in: &digest, at: index * 4)
            }
            return digest
        }

        private mutating func compress(_ bytes: [UInt8], at offset: Int) {
            withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 80) { words in
                for index in 0 ..< 16 {
                    words[index] = bigEndianWord(bytes, at: offset + index * 4)
                }
                for index in 16 ..< 80 {
                    words[index] = Self.rotate(
                        words[index - 3] ^ words[index - 8] ^ words[index - 14] ^ words[index - 16], by: 1
                    )
                }
                var (aa, bb, cc, dd, ee) = (state[0], state[1], state[2], state[3], state[4])
                for index in 0 ..< 80 {
                    let mixed: UInt32 = switch index {
                    case ..<20: ((bb & cc) | (~bb & dd)) &+ 0x5A82_7999
                    case ..<40: (bb ^ cc ^ dd) &+ 0x6ED9_EBA1
                    case ..<60: ((bb & cc) | (bb & dd) | (cc & dd)) &+ 0x8F1B_BCDC
                    default: (bb ^ cc ^ dd) &+ 0xCA62_C1D6
                    }
                    var next = Self.rotate(aa, by: 5) &+ mixed
                    next = next &+ ee &+ words[index]
                    (aa, bb, cc, dd, ee) = (next, aa, Self.rotate(bb, by: 30), cc, dd)
                }
                state[0] &+= aa
                state[1] &+= bb
                state[2] &+= cc
                state[3] &+= dd
                state[4] &+= ee
            }
        }

        private static func rotate(_ value: UInt32, by count: UInt32) -> UInt32 {
            value << count | value >> (32 - count)
        }
    }

    struct HMACSHA1 {
        private var inner = SHA1()
        private var outer = SHA1()

        init(key: [UInt8]) {
            var block = key
            if block.count > 64 {
                var hash = SHA1()
                hash.update(block)
                block = hash.finalize()
            }
            block += [UInt8](repeating: 0, count: 64 - block.count)
            inner.update(block.map { $0 ^ 0x36 })
            outer.update(block.map { $0 ^ 0x5C })
        }

        mutating func update(_ bytes: [UInt8]) {
            inner.update(bytes)
        }

        func finalize() -> [UInt8] {
            var outer = outer
            outer.update(inner.finalize())
            return outer.finalize()
        }

        static func pbkdf2(password: [UInt8], salt: [UInt8], rounds: Int, byteCount: Int) -> [UInt8] {
            let base = HMACSHA1(key: password)
            var key: [UInt8] = []
            var blockIndex: UInt8 = 0
            while key.count < byteCount {
                blockIndex += 1
                var mac = base
                mac.update(salt + [0, 0, 0, blockIndex])
                var digest = mac.finalize()
                var block = digest
                for _ in 1 ..< rounds {
                    mac = base
                    mac.update(digest)
                    digest = mac.finalize()
                    for index in block.indices {
                        block[index] ^= digest[index]
                    }
                }
                key += block
            }
            return Array(key[..<byteCount])
        }
    }

    struct AESBlockEncryptor {
        /// GF(2⁸)에서 2를 곱한다.
        private static func double(_ value: UInt8) -> UInt8 {
            value & 0x80 != 0 ? value << 1 ^ 0x1B : value << 1
        }

        private static let sBox: [UInt8] = {
            var box = [UInt8](repeating: 0, count: 256)
            var value: UInt8 = 1
            var inverse: UInt8 = 1
            repeat {
                value ^= double(value)
                inverse ^= inverse << 1
                inverse ^= inverse << 2
                inverse ^= inverse << 4
                if inverse & 0x80 != 0 {
                    inverse ^= 0x09
                }
                box[Int(value)] = (1 ... 4).reduce(inverse ^ 0x63) { result, shift in
                    let left = inverse << UInt8(shift)
                    let right = inverse >> UInt8(8 - shift)
                    return result ^ left ^ right
                }
            } while value != 1
            box[0] = 0x63
            return box
        }()

        /// SubBytes와 MixColumns를 합친 표. 나머지 세 열은 돌려서 쓴다.
        private static let table: [UInt32] = sBox.map { value in
            bigEndianWord([double(value), value, value, double(value) ^ value], at: 0)
        }

        private let roundKeys: [UInt32]

        /// - Parameter key: 16, 24, 32바이트 중 하나.
        init(key: [UInt8]) {
            func substitute(_ word: UInt32) -> UInt32 {
                var bytes = [UInt8](repeating: 0, count: 4)
                storeBigEndian(word, in: &bytes, at: 0)
                return bigEndianWord(bytes.map { Self.sBox[Int($0)] }, at: 0)
            }
            let keyWordCount = key.count / 4
            var words = stride(from: 0, to: key.count, by: 4).map { start in
                bigEndianWord(key, at: start)
            }
            var constant: UInt8 = 1
            for index in keyWordCount ..< 4 * (keyWordCount + 7) {
                var word = words[index - 1]
                if index % keyWordCount == 0 {
                    word = substitute(word << 8 | word >> 24)
                    word ^= UInt32(constant) << 24
                    constant = Self.double(constant)
                } else if keyWordCount > 6, index % keyWordCount == 4 {
                    word = substitute(word)
                }
                words.append(words[index - keyWordCount] ^ word)
            }
            roundKeys = words
        }

        /// 16바이트 블록들을 제자리에서 따로따로 암호화한다.
        func encrypt(_ blocks: inout [UInt8]) {
            let table = Self.table
            let sBox = Self.sBox
            for start in stride(from: 0, to: blocks.count, by: 16) {
                var w0 = bigEndianWord(blocks, at: start) ^ roundKeys[0]
                var w1 = bigEndianWord(blocks, at: start + 4) ^ roundKeys[1]
                var w2 = bigEndianWord(blocks, at: start + 8) ^ roundKeys[2]
                var w3 = bigEndianWord(blocks, at: start + 12) ^ roundKeys[3]
                func mix(_ a0: UInt32, _ a1: UInt32, _ a2: UInt32, _ a3: UInt32) -> UInt32 {
                    let t1 = table[Int(a1 >> 16 & 0xFF)]
                    let t2 = table[Int(a2 >> 8 & 0xFF)]
                    let t3 = table[Int(a3 & 0xFF)]
                    var mixed = table[Int(a0 >> 24)]
                    mixed ^= t1 >> 8 | t1 << 24
                    mixed ^= t2 >> 16 | t2 << 16
                    mixed ^= t3 >> 24 | t3 << 8
                    return mixed
                }
                var round = 4
                while round < roundKeys.count - 4 {
                    (w0, w1, w2, w3) = (
                        mix(w0, w1, w2, w3) ^ roundKeys[round],
                        mix(w1, w2, w3, w0) ^ roundKeys[round + 1],
                        mix(w2, w3, w0, w1) ^ roundKeys[round + 2],
                        mix(w3, w0, w1, w2) ^ roundKeys[round + 3]
                    )
                    round += 4
                }
                func store(_ column: Int, _ a0: UInt32, _ a1: UInt32, _ a2: UInt32, _ a3: UInt32) {
                    var word = UInt32(sBox[Int(a0 >> 24)]) << 24
                    word |= UInt32(sBox[Int(a1 >> 16 & 0xFF)]) << 16
                    word |= UInt32(sBox[Int(a2 >> 8 & 0xFF)]) << 8
                    word |= UInt32(sBox[Int(a3 & 0xFF)])
                    storeBigEndian(word ^ roundKeys[round + column], in: &blocks, at: start + column * 4)
                }
                store(0, w0, w1, w2, w3)
                store(1, w1, w2, w3, w0)
                store(2, w2, w3, w0, w1)
                store(3, w3, w0, w1, w2)
            }
        }
    }
#endif
