// swiftlint:disable cyclomatic_complexity function_body_length
import Foundation

/// 순수 Swift DEFLATE(RFC 1951) 해제기.
///
/// stored/fixed Huffman/dynamic Huffman 블록과 32KiB 창 참조를 지원한다.
/// 출력 상한(`maxOutputBytes`)을 넘기면 즉시 오류를 던져 압축 폭탄을 막는다.
public enum Inflate {
    /// 기본 출력 상한. Extension 메모리 제약을 고려한 보수적 값이며,
    /// 호출자가 항목 크기를 알면 더 작은 상한을 넘기는 것이 좋다.
    public static let defaultMaxOutputBytes = 128 * 1_024 * 1_024

    public static func decompress(
        _ data: Data,
        maxOutputBytes: Int = defaultMaxOutputBytes
    ) throws -> Data {
        var output = Data()
        _ = try decompress(data, maxOutputBytes: maxOutputBytes) { output.append(contentsOf: $0) }
        return output
    }

    /// 푼 내용을 조각으로 나눠 `sink`에 넘기고, 소비한 입력 바이트 수(바이트 경계로 올림)를 돌려준다.
    /// 입력이 mmap된 파일이면 항목이 커도 메모리는 몇 MiB만 쓴다.
    /// `transform`은 압축을 풀기 전에 입력 조각을 차례로 복호화한다.
    static func decompress(
        _ data: Data,
        maxOutputBytes: Int,
        transform: ((inout [UInt8]) -> Void)? = nil,
        sink: @escaping ([UInt8]) throws -> Void
    ) throws -> Int {
        var decoder = Decoder(
            reader: BitReader(data: data, transform: transform), maxOutputBytes: maxOutputBytes, sink: sink
        )
        try decoder.run()
        return decoder.consumedBytes
    }
}

private struct BitReader {
    private var input: ChunkedByteReader
    private var bitBuffer: UInt32 = 0
    private var bitCount = 0

    init(data: Data, transform: ((inout [UInt8]) -> Void)?) {
        input = ChunkedByteReader(data: data, transform: transform)
    }

    /// 지금까지 소비한 바이트 수(읽다 만 바이트 포함, 버퍼에 남은 비트 제외).
    var consumedBytes: Int {
        input.offset - bitCount / 8
    }

    mutating func readBits(_ count: Int) throws -> Int {
        while bitCount < count {
            guard let byte = input.next() else {
                throw ArchiveError.truncated("DEFLATE 스트림이 중간에 끝났습니다.")
            }
            bitBuffer |= UInt32(byte) << UInt32(bitCount)
            bitCount += 8
        }
        let value = Int(bitBuffer & ((1 << UInt32(count)) - 1))
        bitBuffer >>= UInt32(count)
        bitCount -= count
        return value
    }

    mutating func alignToByteBoundary() {
        let drop = bitCount % 8
        bitBuffer >>= UInt32(drop)
        bitCount -= drop
    }

    mutating func readAlignedByte() throws -> UInt8 {
        // alignToByteBoundary 이후에는 버퍼에 온전한 바이트만 남는다.
        if bitCount >= 8 {
            let value = UInt8(bitBuffer & 0xFF)
            bitBuffer >>= 8
            bitCount -= 8
            return value
        }
        guard let byte = input.next() else {
            throw ArchiveError.truncated("DEFLATE stored 블록이 중간에 끝났습니다.")
        }
        return byte
    }
}

/// 정준(canonical) Huffman 디코더. puff.c 방식의 점진 디코딩을 쓴다.
private struct HuffmanDecoder {
    /// 길이별 코드 개수(인덱스 = 비트 길이).
    let counts: [Int]
    /// (길이, 심볼) 순으로 정렬된 심볼 목록.
    let symbols: [Int]
    let maxLength: Int

    /// 코드 길이 배열로 디코더를 만든다.
    /// 과잉 구독(over-subscribed)이거나, 허용 예외를 넘는 불완전 코드면 오류.
    /// - Parameter allowSingleCode: 거리 코드처럼 심볼이 하나뿐인
    ///   불완전 코드를 허용할지 여부(RFC 1951의 1개 거리 코드 예외).
    init(codeLengths: [Int], allowSingleCode: Bool) throws {
        var counts = [Int](repeating: 0, count: 16)
        for length in codeLengths {
            guard (0 ... 15).contains(length) else {
                throw ArchiveError.corrupt("Huffman 코드 길이가 범위를 벗어났습니다.")
            }
            counts[length] += 1
        }
        let maxLength = counts.lastIndex(where: { $0 > 0 }) ?? 0
        guard maxLength > 0 else {
            throw ArchiveError.corrupt("Huffman 코드가 비어 있습니다.")
        }
        // 완전성 검사: left가 음수면 과잉, 양수면 불완전.
        var left = 1
        for length in 1 ... 15 {
            left <<= 1
            left -= counts[length]
            if left < 0 {
                throw ArchiveError.corrupt("Huffman 코드가 과잉 구독되었습니다.")
            }
        }
        let totalCodes = codeLengths.count(where: { $0 > 0 })
        if left > 0, !(allowSingleCode && totalCodes == 1) {
            throw ArchiveError.corrupt("Huffman 코드가 불완전합니다.")
        }
        // 길이 순 오프셋으로 심볼을 정렬한다.
        var offsets = [Int](repeating: 0, count: 17)
        for length in 1 ... 15 {
            offsets[length + 1] = offsets[length] + counts[length]
        }
        var symbols = [Int](repeating: 0, count: totalCodes)
        for (symbol, length) in codeLengths.enumerated() where length > 0 {
            symbols[offsets[length]] = symbol
            offsets[length] += 1
        }
        self.counts = counts
        self.symbols = symbols
        self.maxLength = maxLength
    }

    func decode(reader: inout BitReader) throws -> Int {
        var code = 0
        var first = 0
        var index = 0
        for length in 1 ... maxLength {
            code |= try reader.readBits(1)
            let count = counts[length]
            if code - first < count {
                return symbols[index + (code - first)]
            }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        throw ArchiveError.corrupt("Huffman 코드를 해석할 수 없습니다.")
    }
}

private struct Decoder {
    /// DEFLATE가 되돌아볼 수 있는 최대 거리(32KiB). 이만큼은 넘기지 않고 남겨 둔다.
    private static let windowByteCount = 32_768
    private static let flushByteCount = 1_024 * 1_024

    var reader: BitReader
    let maxOutputBytes: Int
    let sink: ([UInt8]) throws -> Void
    /// 아직 넘기지 않은 출력. 앞부분은 창 참조에 쓴다.
    private var output: [UInt8] = []
    private var flushedByteCount = 0

    init(reader: BitReader, maxOutputBytes: Int, sink: @escaping ([UInt8]) throws -> Void) {
        self.reader = reader
        self.maxOutputBytes = maxOutputBytes
        self.sink = sink
    }

    var consumedBytes: Int { reader.consumedBytes }

    private var totalByteCount: Int { flushedByteCount + output.count }

    private mutating func flushIfNeeded() throws {
        guard output.count >= Self.flushByteCount else { return }
        let count = output.count - Self.windowByteCount
        try sink(Array(output[..<count]))
        output.removeFirst(count)
        flushedByteCount += count
    }

    mutating func run() throws {
        while true {
            let isFinal = try reader.readBits(1) == 1
            let blockType = try reader.readBits(2)
            switch blockType {
            case 0:
                try decodeStoredBlock()
            case 1:
                let (literal, distance) = try Self.fixedDecoders()
                try decodeCompressedBlock(literal: literal, distance: distance)
            case 2:
                let (literal, distance) = try decodeDynamicHeader()
                try decodeCompressedBlock(literal: literal, distance: distance)
            default:
                throw ArchiveError.corrupt("예약된 DEFLATE 블록 형식을 만났습니다.")
            }
            if isFinal {
                try sink(output)
                return
            }
        }
    }

    private mutating func appendByte(_ byte: UInt8) throws {
        guard totalByteCount < maxOutputBytes else {
            throw ArchiveError.outputTooLarge(limitBytes: maxOutputBytes)
        }
        output.append(byte)
        try flushIfNeeded()
    }

    private mutating func decodeStoredBlock() throws {
        reader.alignToByteBoundary()
        let lengthLow = try Int(reader.readAlignedByte())
        let lengthHigh = try Int(reader.readAlignedByte())
        let length = lengthLow | (lengthHigh << 8)
        let complementLow = try Int(reader.readAlignedByte())
        let complementHigh = try Int(reader.readAlignedByte())
        let complement = complementLow | (complementHigh << 8)
        guard length == (complement ^ 0xFFFF) else {
            throw ArchiveError.corrupt("stored 블록 길이 검사가 실패했습니다.")
        }
        guard totalByteCount + length <= maxOutputBytes else {
            throw ArchiveError.outputTooLarge(limitBytes: maxOutputBytes)
        }
        for _ in 0 ..< length {
            try output.append(reader.readAlignedByte())
        }
        try flushIfNeeded()
    }

    private static func fixedDecoders() throws -> (HuffmanDecoder, HuffmanDecoder) {
        var literalLengths = [Int](repeating: 0, count: 288)
        for symbol in 0 ... 143 { literalLengths[symbol] = 8 }
        for symbol in 144 ... 255 { literalLengths[symbol] = 9 }
        for symbol in 256 ... 279 { literalLengths[symbol] = 7 }
        for symbol in 280 ... 287 { literalLengths[symbol] = 8 }
        // 고정 거리 코드는 5비트 코드 32개(유효 심볼 30개 + 예약 2개)다.
        let distanceLengths = [Int](repeating: 5, count: 32)
        return try (
            HuffmanDecoder(codeLengths: literalLengths, allowSingleCode: false),
            HuffmanDecoder(codeLengths: distanceLengths, allowSingleCode: false)
        )
    }

    private mutating func decodeDynamicHeader() throws -> (HuffmanDecoder, HuffmanDecoder) {
        let literalCount = try reader.readBits(5) + 257
        let distanceCount = try reader.readBits(5) + 1
        let codeLengthCount = try reader.readBits(4) + 4
        guard literalCount <= 288, distanceCount <= 32 else {
            throw ArchiveError.corrupt("dynamic Huffman 헤더가 범위를 벗어났습니다.")
        }
        let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
        var codeLengthLengths = [Int](repeating: 0, count: 19)
        for index in 0 ..< codeLengthCount {
            codeLengthLengths[order[index]] = try reader.readBits(3)
        }
        let codeLengthDecoder = try HuffmanDecoder(
            codeLengths: codeLengthLengths, allowSingleCode: false
        )

        let total = literalCount + distanceCount
        var lengths: [Int] = []
        lengths.reserveCapacity(total)
        while lengths.count < total {
            let symbol = try codeLengthDecoder.decode(reader: &reader)
            switch symbol {
            case 0 ... 15:
                lengths.append(symbol)
            case 16:
                guard let previous = lengths.last else {
                    throw ArchiveError.corrupt("반복할 이전 코드 길이가 없습니다.")
                }
                let repeatCount = try reader.readBits(2) + 3
                guard lengths.count + repeatCount <= total else {
                    throw ArchiveError.corrupt("코드 길이 반복이 범위를 벗어났습니다.")
                }
                lengths.append(contentsOf: repeatElement(previous, count: repeatCount))
            case 17:
                let repeatCount = try reader.readBits(3) + 3
                guard lengths.count + repeatCount <= total else {
                    throw ArchiveError.corrupt("코드 길이 반복이 범위를 벗어났습니다.")
                }
                lengths.append(contentsOf: repeatElement(0, count: repeatCount))
            case 18:
                let repeatCount = try reader.readBits(7) + 11
                guard lengths.count + repeatCount <= total else {
                    throw ArchiveError.corrupt("코드 길이 반복이 범위를 벗어났습니다.")
                }
                lengths.append(contentsOf: repeatElement(0, count: repeatCount))
            default:
                throw ArchiveError.corrupt("알 수 없는 코드 길이 심볼입니다.")
            }
        }
        // 블록 끝 심볼(256)에 코드가 없으면 잘못된 스트림이다.
        guard lengths[256] != 0 else {
            throw ArchiveError.corrupt("블록 끝 심볼에 Huffman 코드가 없습니다.")
        }
        let literal = try HuffmanDecoder(
            codeLengths: Array(lengths[..<literalCount]), allowSingleCode: false
        )
        let distanceLengths = Array(lengths[literalCount...])
        // 거리 코드는 심볼이 하나뿐이거나, 코드가 하나도 없이
        // 거리 참조가 없을 때(zlib이 만드는 형태)를 허용한다.
        let distance: HuffmanDecoder = if distanceLengths.allSatisfy({ $0 == 0 }) {
            try HuffmanDecoder(codeLengths: [1], allowSingleCode: true)
        } else {
            try HuffmanDecoder(
                codeLengths: distanceLengths, allowSingleCode: true
            )
        }
        return (literal, distance)
    }

    private mutating func decodeCompressedBlock(
        literal: HuffmanDecoder,
        distance: HuffmanDecoder
    ) throws {
        let lengthBases = [
            3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
            35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
        ]
        let lengthExtraBits = [
            0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
            3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
        ]
        let distanceBases = [
            1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
            257, 385, 513, 769, 1_025, 1_537, 2_049, 3_073, 4_097, 6_145,
            8_193, 12_289, 16_385, 24_577,
        ]
        let distanceExtraBits = [
            0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
            7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
        ]

        while true {
            let symbol = try literal.decode(reader: &reader)
            switch symbol {
            case 0 ... 255:
                try appendByte(UInt8(symbol))
            case 256:
                return
            case 257 ... 285:
                let lengthIndex = symbol - 257
                var length = lengthBases[lengthIndex]
                if lengthExtraBits[lengthIndex] > 0 {
                    length += try reader.readBits(lengthExtraBits[lengthIndex])
                }
                let distanceSymbol = try distance.decode(reader: &reader)
                guard distanceSymbol < 30 else {
                    throw ArchiveError.corrupt("거리 심볼이 범위를 벗어났습니다.")
                }
                var distanceValue = distanceBases[distanceSymbol]
                if distanceExtraBits[distanceSymbol] > 0 {
                    distanceValue += try reader.readBits(distanceExtraBits[distanceSymbol])
                }
                guard distanceValue <= output.count else {
                    throw ArchiveError.corrupt("창 참조가 출력 시작보다 앞을 가리킵니다.")
                }
                guard totalByteCount + length <= maxOutputBytes else {
                    throw ArchiveError.outputTooLarge(limitBytes: maxOutputBytes)
                }
                var sourceIndex = output.count - distanceValue
                for _ in 0 ..< length {
                    output.append(output[sourceIndex])
                    sourceIndex += 1
                }
                try flushIfNeeded()
            default:
                throw ArchiveError.corrupt("리터럴/길이 심볼이 범위를 벗어났습니다.")
            }
        }
    }
}

// swiftlint:enable cyclomatic_complexity function_body_length
