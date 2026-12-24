import Foundation
#if canImport(CommonCrypto)
    import CommonCrypto
    import CryptoKit
#endif

/// 7z의 비밀번호 키(SHA-256 반복). 같은 소금값의 키는 다시 만들지 않는다.
final class SevenZipKeys {
    private struct Parameters: Hashable {
        var salt: [UInt8]
        var power: Int
    }

    /// 7-Zip이 푸는 상한과 같다. 더 큰 값은 기기를 멈추게 하려는 파일이다.
    static let maxPower = 24
    static let rawKeyPower = 0x3F

    private let password: [UInt8]
    private let checkCancelled: () throws -> Void
    private var cache: [Parameters: [UInt8]] = [:]

    init(password: String, checkCancelled: @escaping () throws -> Void) {
        self.password = password.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
        self.checkCancelled = checkCancelled
    }

    func key(salt: [UInt8], power: Int) throws -> [UInt8] {
        let parameters = Parameters(salt: salt, power: power)
        if let key = cache[parameters] { return key }
        let key = try derive(salt: salt, power: power)
        cache[parameters] = key
        return key
    }

    private func derive(salt: [UInt8], power: Int) throws -> [UInt8] {
        if power == Self.rawKeyPower {
            let raw = (salt + password).prefix(32)
            return Array(raw) + [UInt8](repeating: 0, count: 32 - raw.count)
        }
        let unit = salt + password + [UInt8](repeating: 0, count: 8)
        let rounds = 1 << power
        let batch = min(rounds, max(1, 65_536 / unit.count))
        var block = Array(repeatElement(unit, count: batch).joined())
        var hash = SHA256Hash()
        var round = 0
        while round < rounds {
            try checkCancelled()
            let count = min(batch, rounds - round)
            for index in 0 ..< count {
                let counter = UInt64(round + index)
                let offset = (index + 1) * unit.count - 8
                for shift in 0 ..< 4 { block[offset + shift] = UInt8(truncatingIfNeeded: counter >> UInt64(8 * shift)) }
            }
            hash.update(count == batch ? block : Array(block[..<(count * unit.count)]))
            round += count
        }
        return hash.finalize()
    }
}

struct AESProperties {
    var power: Int
    var salt: [UInt8]
    var vector: [UInt8]

    init(_ bytes: [UInt8]) throws {
        guard let first = bytes.first else { throw NativeArchiveError.corrupt }
        power = Int(first & 0x3F)
        guard power <= SevenZipKeys.maxPower || power == SevenZipKeys.rawKeyPower else {
            throw NativeArchiveError.unsupported
        }
        salt = []
        vector = [UInt8](repeating: 0, count: 16)
        guard first & 0xC0 != 0 else { return }
        guard bytes.count >= 2 else { throw NativeArchiveError.corrupt }
        let saltCount = Int(first >> 7) + Int(bytes[1] >> 4)
        let vectorCount = Int(first >> 6 & 1) + Int(bytes[1] & 0x0F)
        guard bytes.count == 2 + saltCount + vectorCount else { throw NativeArchiveError.corrupt }
        salt = Array(bytes[2 ..< 2 + saltCount])
        vector.replaceSubrange(0 ..< vectorCount, with: bytes[(2 + saltCount)...])
    }
}

extension Filters {
    static func aes(key: [UInt8], vector: [UInt8]) throws -> FilterSource.Transform {
        let decryptor = try CBCDecryptor(key: key, vector: vector)
        return { bytes, count in
            guard count % 16 == 0 else { throw NativeArchiveError.corrupt }
            if count > 0 { try decryptor.decrypt(bytes, count: count) }
            return count
        }
    }
}

#if canImport(CommonCrypto)
    struct SHA256Hash {
        private var hash = SHA256()

        mutating func update(_ bytes: [UInt8]) {
            hash.update(data: bytes)
        }

        func finalize() -> [UInt8] {
            Array(hash.finalize())
        }
    }

    /// AES-256 CBC 복호화(채움 없음).
    final class CBCDecryptor {
        private var cryptor: CCCryptorRef?

        init(key: [UInt8], vector: [UInt8]) throws {
            let status = CCCryptorCreate(
                CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(0),
                key, key.count, vector, &cryptor
            )
            guard status == kCCSuccess else { throw NativeArchiveError.unsupported }
        }

        deinit {
            if let cryptor { CCCryptorRelease(cryptor) }
        }

        func decrypt(_ bytes: UnsafeMutablePointer<UInt8>, count: Int) throws {
            var movedByteCount = 0
            let status = CCCryptorUpdate(cryptor, bytes, count, bytes, count, &movedByteCount)
            guard status == kCCSuccess, movedByteCount == count else { throw NativeArchiveError.corrupt }
        }
    }
#else
    /// CommonCrypto가 없는 개발 환경(Linux) 전용 폴백. 실제 앱에서는 위 경로만 실행된다.
    struct SHA256Hash {
        /// 소수의 세제곱근 소수부(표준 상수).
        private static let constants: [UInt32] = [
            0x428A_2F98, 0x7137_4491, 0xB5C0_FBCF, 0xE9B5_DBA5, 0x3956_C25B, 0x59F1_11F1, 0x923F_82A4, 0xAB1C_5ED5,
            0xD807_AA98, 0x1283_5B01, 0x2431_85BE, 0x550C_7DC3, 0x72BE_5D74, 0x80DE_B1FE, 0x9BDC_06A7, 0xC19B_F174,
            0xE49B_69C1, 0xEFBE_4786, 0x0FC1_9DC6, 0x240C_A1CC, 0x2DE9_2C6F, 0x4A74_84AA, 0x5CB0_A9DC, 0x76F9_88DA,
            0x983E_5152, 0xA831_C66D, 0xB003_27C8, 0xBF59_7FC7, 0xC6E0_0BF3, 0xD5A7_9147, 0x06CA_6351, 0x1429_2967,
            0x27B7_0A85, 0x2E1B_2138, 0x4D2C_6DFC, 0x5338_0D13, 0x650A_7354, 0x766A_0ABB, 0x81C2_C92E, 0x9272_2C85,
            0xA2BF_E8A1, 0xA81A_664B, 0xC24B_8B70, 0xC76C_51A3, 0xD192_E819, 0xD699_0624, 0xF40E_3585, 0x106A_A070,
            0x19A4_C116, 0x1E37_6C08, 0x2748_774C, 0x34B0_BCB5, 0x391C_0CB3, 0x4ED8_AA4A, 0x5B9C_CA4F, 0x682E_6FF3,
            0x748F_82EE, 0x78A5_636F, 0x84C8_7814, 0x8CC7_0208, 0x90BE_FFFA, 0xA450_6CEB, 0xBEF9_A3F7, 0xC671_78F2,
        ]

        private var state: [UInt32] = [
            0x6A09_E667, 0xBB67_AE85, 0x3C6E_F372, 0xA54F_F53A, 0x510E_527F, 0x9B05_688C, 0x1F83_D9AB, 0x5BE0_CD19,
        ]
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
            var padding: [UInt8] = [0x80] + [UInt8](repeating: 0, count: (119 - pending.count) % 64)
            withUnsafeBytes(of: (byteCount * 8).bigEndian) { padding += $0 }
            copy.update(padding)
            return copy.state.flatMap { word in withUnsafeBytes(of: word.bigEndian) { Array($0) } }
        }

        private mutating func compress(_ bytes: [UInt8], at offset: Int) {
            func rotate(_ value: UInt32, _ count: UInt32) -> UInt32 { value >> count | value << (32 - count) }
            withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 64) { words in
                for index in 0 ..< 16 {
                    let at = offset + index * 4
                    let high = UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
                    words[index] = high | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
                }
                for index in 16 ..< 64 {
                    let old = words[index - 15]
                    let recent = words[index - 2]
                    let first = rotate(old, 7) ^ rotate(old, 18) ^ old >> 3
                    let second = rotate(recent, 17) ^ rotate(recent, 19) ^ recent >> 10
                    words[index] = words[index - 16] &+ first &+ words[index - 7] &+ second
                }
                var (aa, bb, cc, dd) = (state[0], state[1], state[2], state[3])
                var (ee, ff, gg, hh) = (state[4], state[5], state[6], state[7])
                for index in 0 ..< 64 {
                    let choose = ee & ff ^ ~ee & gg
                    let sum = rotate(ee, 6) ^ rotate(ee, 11) ^ rotate(ee, 25)
                    let first = hh &+ sum &+ choose &+ Self.constants[index] &+ words[index]
                    let majority = aa & bb ^ aa & cc ^ bb & cc
                    let second = (rotate(aa, 2) ^ rotate(aa, 13) ^ rotate(aa, 22)) &+ majority
                    (hh, gg, ff, ee) = (gg, ff, ee, dd &+ first)
                    (dd, cc, bb, aa) = (cc, bb, aa, first &+ second)
                }
                for (index, value) in [aa, bb, cc, dd, ee, ff, gg, hh].enumerated() { state[index] &+= value }
            }
        }
    }

    final class CBCDecryptor {
        private static func double(_ value: UInt8) -> UInt8 { value & 0x80 != 0 ? value << 1 ^ 0x1B : value << 1 }

        private static let sBox: [UInt8] = {
            var box = [UInt8](repeating: 0x63, count: 256)
            var value: UInt8 = 1
            var inverse: UInt8 = 1
            repeat {
                value ^= double(value)
                inverse ^= inverse << 1
                inverse ^= inverse << 2
                inverse ^= inverse << 4
                if inverse & 0x80 != 0 { inverse ^= 0x09 }
                box[Int(value)] = (1 ... 4).reduce(inverse ^ 0x63) { result, shift in
                    let left = inverse << UInt8(shift)
                    let right = inverse >> UInt8(8 - shift)
                    return result ^ left ^ right
                }
            } while value != 1
            return box
        }()

        private static let inverseBox: [UInt8] = {
            var inverse = [UInt8](repeating: 0, count: 256)
            for (index, value) in sBox.enumerated() { inverse[Int(value)] = UInt8(index) }
            return inverse
        }()

        /// InvMixColumns에서 한 바이트가 내는 열(첫 줄 기준, 리틀 엔디언).
        private static let mixTable: [UInt32] = (0 ..< 256).map { index in
            let one = UInt8(index)
            let two = double(one)
            let four = double(two)
            let eight = double(four)
            let bytes = [eight ^ four ^ two, eight ^ one, eight ^ four ^ one, eight ^ two ^ one]
            return bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }

        private var roundKeys: [UInt8]
        private var vector: [UInt8]

        init(key: [UInt8], vector: [UInt8]) throws {
            roundKeys = key
            self.vector = vector
            var constant: UInt8 = 1
            for word in 8 ..< 60 {
                var next = Array(roundKeys[(word * 4 - 4)...])
                if word % 8 == 0 {
                    next = [next[1], next[2], next[3], next[0]].map { Self.sBox[Int($0)] }
                    next[0] ^= constant
                    constant = Self.double(constant)
                } else if word % 8 == 4 {
                    next = next.map { Self.sBox[Int($0)] }
                }
                for index in 0 ..< 4 { roundKeys.append(roundKeys[word * 4 - 32 + index] ^ next[index]) }
            }
        }

        func decrypt(_ bytes: UnsafeMutablePointer<UInt8>, count: Int) throws {
            for start in stride(from: 0, to: count, by: 16) { decryptBlock(bytes + start) }
        }

        private func decryptBlock(_ block: UnsafeMutablePointer<UInt8>) {
            let box = Self.inverseBox
            let mix = Self.mixTable
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 32) { work in
                for index in 0 ..< 16 {
                    work[16 + index] = block[index]
                    block[index] ^= roundKeys[224 + index]
                }
                for round in stride(from: 13, through: 0, by: -1) {
                    // InvShiftRows와 InvSubBytes, 이어서 라운드 키.
                    for index in 0 ..< 16 {
                        work[index] = box[Int(block[(index + 16 - 4 * (index % 4)) % 16])] ^ roundKeys[round * 16 + index]
                    }
                    for column in 0 ..< 4 {
                        var word: UInt32 = 0
                        for row in 0 ..< 4 {
                            let shift = UInt32(8 * row)
                            let value = work[column * 4 + row]
                            let term = round == 0 ? UInt32(value) : mix[Int(value)]
                            word ^= shift == 0 ? term : term << shift | term >> (32 - shift)
                        }
                        Filters.store32(word, to: block + column * 4)
                    }
                }
                for index in 0 ..< 16 {
                    block[index] ^= vector[index]
                    vector[index] = work[16 + index]
                }
            }
        }
    }
#endif
