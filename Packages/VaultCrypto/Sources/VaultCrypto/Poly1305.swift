// swiftlint:disable identifier_name function_body_length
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

        // 완전 축소 후 (acc + pad) mod 2^128
        var h = absorb(message, r: r)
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

    /// 메시지를 16바이트 블록마다 누적기에 더하고 r을 곱합니다.
    private static func absorb(_ message: [UInt8], r: [UInt64]) -> [UInt64] {
        var h = [UInt64](repeating: 0, count: 5)
        let fullByteCount = message.count / 16 * 16
        message.withUnsafeBytes { bytes in
            // 16바이트 블록 뒤에 붙는 1은 2^128 자리입니다.
            absorbBlocks(UnsafeRawBufferPointer(rebasing: bytes[..<fullByteCount]), highBit: 1 << 24, r: r, into: &h)
        }
        if fullByteCount < message.count {
            // 짧은 마지막 블록은 데이터 바로 뒤에 1을 붙이고 0으로 채웁니다.
            var block = Array(message[fullByteCount...]) + [1]
            block += [UInt8](repeating: 0, count: 16 - block.count)
            block.withUnsafeBytes { absorbBlocks($0, highBit: 0, r: r, into: &h) }
        }
        return h
    }

    /// 모든 파일 내용이 이 반복문을 지나므로 블록마다 배열을 만들지 않고
    /// 지역 변수만 씁니다(이슈 #12). `bytes` 길이는 16의 배수여야 합니다.
    private static func absorbBlocks(
        _ bytes: UnsafeRawBufferPointer,
        highBit: UInt64,
        r: [UInt64],
        into h: inout [UInt64]
    ) {
        let (r0, r1, r2, r3, r4) = (r[0], r[1], r[2], r[3], r[4])
        let (s1, s2, s3, s4) = (r1 &* 5, r2 &* 5, r3 &* 5, r4 &* 5)
        var (h0, h1, h2, h3, h4) = (h[0], h[1], h[2], h[3], h[4])
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let low = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            let high = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
            h0 &+= low & 0x3FFFFFF
            h1 &+= (low >> 26) & 0x3FFFFFF
            h2 &+= ((low >> 52) | (high << 12)) & 0x3FFFFFF
            h3 &+= (high >> 14) & 0x3FFFFFF
            h4 &+= (high >> 40) | highBit
            let d0 = h0 &* r0 &+ h1 &* s4 &+ h2 &* s3 &+ h3 &* s2 &+ h4 &* s1
            var d1 = h0 &* r1 &+ h1 &* r0 &+ h2 &* s4 &+ h3 &* s3 &+ h4 &* s2
            var d2 = h0 &* r2 &+ h1 &* r1 &+ h2 &* r0 &+ h3 &* s4 &+ h4 &* s3
            var d3 = h0 &* r3 &+ h1 &* r2 &+ h2 &* r1 &+ h3 &* r0 &+ h4 &* s4
            var d4 = h0 &* r4 &+ h1 &* r3 &+ h2 &* r2 &+ h3 &* r1 &+ h4 &* r0
            d1 &+= d0 >> 26
            d2 &+= d1 >> 26
            d3 &+= d2 >> 26
            d4 &+= d3 >> 26
            h0 = (d0 & 0x3FFFFFF) &+ (d4 >> 26) &* 5
            h1 = (d1 & 0x3FFFFFF) &+ (h0 >> 26)
            h0 &= 0x3FFFFFF
            h2 = d2 & 0x3FFFFFF
            h3 = d3 & 0x3FFFFFF
            h4 = d4 & 0x3FFFFFF
        }
        h = [h0, h1, h2, h3, h4]
    }
}

// swiftlint:enable identifier_name function_body_length
