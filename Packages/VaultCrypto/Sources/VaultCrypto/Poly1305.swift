// swiftlint:disable identifier_name function_body_length cyclomatic_complexity
// Poly1305 표준 표기(r, s, h, g)와 단일 패스 구조를 그대로 사용합니다.
/// Poly1305 일회용 인증자 (radix 2^26, SecretBox 전용 내부 구현).
enum Poly1305 {
    static func tag(message: [UInt8], key: [UInt8]) -> [UInt8] {
        precondition(key.count == 32)
        // r = le128(key[0..<16]) clamped, 26비트 림으로 분해
        var rBytes = Array(key[0 ..< 16])
        rBytes[3] &= 15
        rBytes[7] &= 15
        rBytes[11] &= 15
        rBytes[15] &= 15
        rBytes[4] &= 252
        rBytes[8] &= 252
        rBytes[12] &= 252
        let r = limbs(from: rBytes)
        let s = r.map { $0 &* 5 }
        var accumulator = [UInt64](repeating: 0, count: 5)

        var offset = 0
        while offset < message.count {
            let blockLength = min(16, message.count - offset)
            var block = Array(message[offset ..< offset + blockLength])
            block.append(1)
            while block.count < 17 { block.append(0) }
            let blockLimbs = limbs(from: Array(block[0 ..< 16]))
            for index in 0 ..< 5 { accumulator[index] &+= blockLimbs[index] }
            // 17번째 바이트의 1 비트는 2^128 자리이며, 블록 길이가 16일 때만 hibit로 더해집니다.
            if blockLength == 16 {
                accumulator[4] &+= 1 << 24
            }
            // 짧은 블록은 데이터 뒤에 붙인 1 바이트가 limbs에 이미 반영되어 있습니다.
            accumulator = multiply(accumulator, r: r, s: s)
            offset += blockLength
        }

        // 완전 축소 후 (acc + pad) mod 2^128
        var h = accumulator
        for _ in 0 ..< 2 {
            var carry: UInt64 = 0
            for index in 0 ..< 5 {
                h[index] &+= carry
                carry = h[index] >> 26
                h[index] &= 0x3FFFFFF
            }
            h[0] &+= carry &* 5
            carry = h[0] >> 26
            h[0] &= 0x3FFFFFF
            h[1] &+= carry
        }
        // h + -p 선택 (상수 시간에 가깝게)
        var g = [UInt64](repeating: 0, count: 5)
        g[0] = h[0] &+ 5
        var carry = g[0] >> 26
        g[0] &= 0x3FFFFFF
        for index in 1 ..< 4 {
            g[index] = h[index] &+ carry
            carry = g[index] >> 26
            g[index] &= 0x3FFFFFF
        }
        g[4] = h[4] &+ carry &- (1 << 26)
        // g[4]의 상위 비트가 서 있으면 h < p 이므로 h 유지, 아니면 g 선택
        let mask = (g[4] >> 63) &- 1 // h >= p 이면 모두 1, 아니면 0
        let notMask = ~mask
        for index in 0 ..< 5 {
            h[index] = (h[index] & notMask) | (g[index] & mask)
        }
        // 림을 128비트 리틀엔디언으로 직렬화하고 pad를 더합니다.
        var serialized = [UInt8](repeating: 0, count: 16)
        for index in 0 ..< 5 {
            let bitPosition = index * 26
            var value = h[index]
            var position = bitPosition
            while value != 0, position < 128 {
                let byteIndex = position / 8
                let shift = position % 8
                serialized[byteIndex] |= UInt8((value << UInt64(shift)) & 0xFF)
                value >>= UInt64(8 - shift)
                position += 8 - shift
            }
        }
        var result = [UInt8](repeating: 0, count: 16)
        var addCarry: UInt16 = 0
        for index in 0 ..< 16 {
            let sum = UInt16(serialized[index]) + UInt16(key[16 + index]) + addCarry
            result[index] = UInt8(sum & 0xFF)
            addCarry = sum >> 8
        }
        return result
    }

    private static func limbs(from bytes: [UInt8]) -> [UInt64] {
        precondition(bytes.count == 16)
        func load32(_ offset: Int) -> UInt64 {
            UInt64(bytes[offset]) | UInt64(bytes[offset + 1]) << 8
                | UInt64(bytes[offset + 2]) << 16 | UInt64(bytes[offset + 3]) << 24
        }
        let t0 = load32(0)
        let t1 = load32(4)
        let t2 = load32(8)
        let t3 = load32(12)
        return [
            t0 & 0x3FFFFFF,
            ((t0 >> 26) | (t1 << 6)) & 0x3FFFFFF,
            ((t1 >> 20) | (t2 << 12)) & 0x3FFFFFF,
            ((t2 >> 14) | (t3 << 18)) & 0x3FFFFFF,
            (t3 >> 8) & 0x3FFFFFF,
        ]
    }

    private static func multiply(_ h: [UInt64], r: [UInt64], s: [UInt64]) -> [UInt64] {
        var d = [UInt64](repeating: 0, count: 5)
        d[0] = h[0] &* r[0] &+ h[1] &* s[4] &+ h[2] &* s[3] &+ h[3] &* s[2] &+ h[4] &* s[1]
        d[1] = h[0] &* r[1] &+ h[1] &* r[0] &+ h[2] &* s[4] &+ h[3] &* s[3] &+ h[4] &* s[2]
        d[2] = h[0] &* r[2] &+ h[1] &* r[1] &+ h[2] &* r[0] &+ h[3] &* s[4] &+ h[4] &* s[3]
        d[3] = h[0] &* r[3] &+ h[1] &* r[2] &+ h[2] &* r[1] &+ h[3] &* r[0] &+ h[4] &* s[4]
        d[4] = h[0] &* r[4] &+ h[1] &* r[3] &+ h[2] &* r[2] &+ h[3] &* r[1] &+ h[4] &* r[0]
        var carry: UInt64 = 0
        for index in 0 ..< 5 {
            d[index] &+= carry
            carry = d[index] >> 26
            d[index] &= 0x3FFFFFF
        }
        d[0] &+= carry &* 5
        carry = d[0] >> 26
        d[0] &= 0x3FFFFFF
        d[1] &+= carry
        return d
    }
}

// swiftlint:enable identifier_name function_body_length cyclomatic_complexity
