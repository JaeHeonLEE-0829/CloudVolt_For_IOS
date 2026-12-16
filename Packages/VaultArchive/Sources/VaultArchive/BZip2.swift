// swiftlint:disable cyclomatic_complexity function_body_length
import Foundation

/// 순수 Swift BZIP2 해제기.
///
/// 블록 헤더, Huffman 디코딩, MTF + RUNA/RUNB 런 길이, BWT 역변환,
/// 1단계 RLE, 블록 CRC와 전체(combined) CRC 검증을 자체 구현한다.
/// 연결된 다중 스트림(concatenated stream)도 지원한다.
/// 출력 상한(`maxOutputBytes`)을 넘기면 즉시 오류를 던져 압축 폭탄을 막는다.
/// 구형 무작위화(randomised) 블록은 지원하지 않는다.
public enum BZip2 {
    /// 기본 출력 상한. `Inflate`와 같은 값을 쓴다.
    public static let defaultMaxOutputBytes = Inflate.defaultMaxOutputBytes

    public static func decompress(
        _ data: Data,
        maxOutputBytes: Int = defaultMaxOutputBytes
    ) throws -> Data {
        var output = Data()
        try decompress(data, maxOutputBytes: maxOutputBytes) { output.append(contentsOf: $0) }
        return output
    }

    /// 푼 내용을 블록마다 `sink`에 넘긴다.
    static func decompress(
        _ data: Data,
        maxOutputBytes: Int,
        sink: ([UInt8]) throws -> Void
    ) throws {
        guard maxOutputBytes >= 0 else {
            throw ArchiveError.outputTooLarge(limitBytes: maxOutputBytes)
        }
        var decoder = Decoder(bytes: data.zeroBased, maxOutputBytes: maxOutputBytes)
        try decoder.run(sink: sink)
    }

    /// BZIP2 전용 CRC-32(다항식 0x04C11DB7, MSB 우선, 반전 없음).
    /// ZIP/GZIP의 IEEE CRC-32와 다르므로 `ArchiveCRC32`를 쓰지 않는다.
    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            let index = Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)
            crc = (crc << 8) ^ crcTable[index]
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let crcTable: [UInt32] = (0 ..< 256).map { value in
        var crc = UInt32(value) << 24
        for _ in 0 ..< 8 {
            crc = (crc & 0x8000_0000) != 0
                ? (crc << 1) ^ 0x04C1_1DB7
                : crc << 1
        }
        return crc
    }
}

/// MSB 우선 비트 리더. BZIP2 비트 스트림은 최상위 비트부터 읽는다.
private struct BitReader {
    private var input: ChunkedByteReader
    private var bitBuffer: UInt64 = 0
    private var bitCount = 0

    init(data: Data, startIndex: Int) {
        input = ChunkedByteReader(data: data, offset: startIndex)
    }

    /// 바이트 경계 정렬 후 다음 스트림이 시작되는 바이트 인덱스.
    var nextByteIndex: Int {
        input.offset - bitCount / 8
    }

    mutating func readBits(_ count: Int) throws -> UInt64 {
        while bitCount < count {
            guard let byte = input.next() else {
                throw ArchiveError.truncated("BZIP2 스트림이 중간에 끝났습니다.")
            }
            bitBuffer = (bitBuffer << 8) | UInt64(byte)
            bitCount += 8
        }
        let shift = bitCount - count
        let value = (bitBuffer >> UInt64(shift))
            & ((UInt64(1) << UInt64(count)) - 1)
        bitCount -= count
        bitBuffer = bitCount == 0
            ? 0
            : bitBuffer & ((UInt64(1) << UInt64(bitCount)) - 1)
        return value
    }

    mutating func readBit() throws -> Int {
        try Int(readBits(1))
    }

    mutating func alignToByteBoundary() {
        let drop = bitCount % 8
        bitCount -= drop
        bitBuffer = bitCount == 0
            ? 0
            : bitBuffer & ((UInt64(1) << UInt64(bitCount)) - 1)
    }
}

/// 정준(canonical) Huffman 디코더. 코드 길이는 1...20비트다.
private struct HuffmanTable {
    /// 길이별 코드 개수(인덱스 = 비트 길이).
    let counts: [Int]
    /// (길이, 심볼) 순으로 정렬된 심볼 목록.
    let symbols: [Int]
    let maxLength: Int

    init(lengths: [Int]) throws {
        var counts = [Int](repeating: 0, count: 21)
        for length in lengths {
            guard (1 ... 20).contains(length) else {
                throw ArchiveError.corrupt(
                    "BZIP2 Huffman 코드 길이가 범위를 벗어났습니다."
                )
            }
            counts[length] += 1
        }
        // 과잉 구독만 거부한다. 불완전 코드는 디코딩 시점에 걸러진다.
        var left = 1
        for length in 1 ... 20 {
            left <<= 1
            left -= counts[length]
            guard left >= 0 else {
                throw ArchiveError.corrupt("BZIP2 Huffman 코드가 과잉 구독되었습니다.")
            }
        }
        var offsets = [Int](repeating: 0, count: 22)
        for length in 1 ... 20 {
            offsets[length + 1] = offsets[length] + counts[length]
        }
        var symbols = [Int](repeating: 0, count: lengths.count)
        for (symbol, length) in lengths.enumerated() {
            symbols[offsets[length]] = symbol
            offsets[length] += 1
        }
        self.counts = counts
        self.symbols = symbols
        maxLength = counts.lastIndex(where: { $0 > 0 }) ?? 0
    }

    func decode(reader: inout BitReader) throws -> Int {
        var code = 0
        var first = 0
        var index = 0
        for length in 1 ... maxLength {
            code = try (code << 1) | (reader.readBit())
            let count = counts[length]
            if code - first < count {
                return symbols[index + (code - first)]
            }
            index += count
            first = (first + count) << 1
        }
        throw ArchiveError.corrupt("BZIP2 Huffman 코드를 해석할 수 없습니다.")
    }
}

/// 50개 심볼마다 셀렉터가 가리키는 Huffman 테이블을 교체하며 읽는다.
private struct SymbolSource {
    let tables: [HuffmanTable]
    let selectors: [Int]
    var selectorIndex: Int
    var remainingInGroup: Int
    var currentTable: HuffmanTable

    init(tables: [HuffmanTable], selectors: [Int]) {
        self.tables = tables
        self.selectors = selectors
        selectorIndex = 1
        remainingInGroup = 50
        currentTable = tables[selectors[0]]
    }

    mutating func next(reader: inout BitReader) throws -> Int {
        if remainingInGroup == 0 {
            guard selectorIndex < selectors.count else {
                throw ArchiveError.corrupt("BZIP2 셀렉터가 부족합니다.")
            }
            currentTable = tables[selectors[selectorIndex]]
            selectorIndex += 1
            remainingInGroup = 50
        }
        remainingInGroup -= 1
        return try currentTable.decode(reader: &reader)
    }
}

private struct Decoder {
    let bytes: Data
    let maxOutputBytes: Int
    var outputByteCount = 0

    private static let blockMagic: UInt64 = 0x3141_5926_5359
    private static let endMagic: UInt64 = 0x1772_4538_5090

    mutating func run(sink: ([UInt8]) throws -> Void) throws {
        var offset = 0
        while true {
            guard bytes.count - offset >= 4 else {
                throw ArchiveError.truncated("BZIP2 헤더가 중간에 잘렸습니다.")
            }
            guard bytes[offset] == 0x42, bytes[offset + 1] == 0x5A,
                  bytes[offset + 2] == 0x68
            else {
                throw ArchiveError.corrupt("BZIP2 서명이 올바르지 않습니다.")
            }
            let level = bytes[offset + 3]
            guard (0x31 ... 0x39).contains(level) else {
                throw ArchiveError.corrupt("BZIP2 블록 크기 숫자가 올바르지 않습니다.")
            }
            let blockSize = Int(level - 0x30) * 100_000
            var reader = BitReader(data: bytes, startIndex: offset + 4)
            var combinedCRC: UInt32 = 0
            while true {
                let magic = try reader.readBits(48)
                if magic == Self.endMagic {
                    let stored = try UInt32(reader.readBits(32))
                    guard stored == combinedCRC else {
                        throw ArchiveError.corrupt(
                            "BZIP2 전체 CRC 검사가 실패했습니다. 파일이 손상되었을 수 있습니다."
                        )
                    }
                    break
                }
                guard magic == Self.blockMagic else {
                    throw ArchiveError.corrupt("BZIP2 블록 서명이 올바르지 않습니다.")
                }
                let blockCRC = try UInt32(reader.readBits(32))
                let blockOutput = try decodeBlock(
                    reader: &reader, blockSize: blockSize
                )
                guard BZip2.checksum(blockOutput) == blockCRC else {
                    throw ArchiveError.corrupt(
                        "BZIP2 블록 CRC 검사가 실패했습니다. 파일이 손상되었을 수 있습니다."
                    )
                }
                combinedCRC = ((combinedCRC << 1) | (combinedCRC >> 31)) ^ blockCRC
                outputByteCount += blockOutput.count
                try sink(blockOutput)
            }
            reader.alignToByteBoundary()
            offset = reader.nextByteIndex
            if offset >= bytes.count {
                return
            }
            // 뒤에 데이터가 남으면 연결된 다음 스트림으로 본다.
            // 헤더 검사를 통과하지 못하면 손상으로 처리한다.
        }
    }

    /// 블록 하나를 풀어 최종 바이트(RLE1 해제 완료)를 반환한다.
    private mutating func decodeBlock(
        reader: inout BitReader,
        blockSize: Int
    ) throws -> [UInt8] {
        let randomised = try reader.readBit()
        guard randomised == 0 else {
            throw ArchiveError.unsupportedFeature(
                "구형 BZIP2 무작위화(randomised) 블록은 지원하지 않습니다."
            )
        }
        let origPtr = try Int(reader.readBits(24))

        // 사용 심볼 맵: 16개 그룹 비트 + 그룹별 16비트.
        var groupUsed = [Bool](repeating: false, count: 16)
        for group in 0 ..< 16 {
            groupUsed[group] = try reader.readBit() == 1
        }
        var inUse: [UInt8] = []
        for group in 0 ..< 16 where groupUsed[group] {
            for index in 0 ..< 16 where try reader.readBit() == 1 {
                inUse.append(UInt8(group * 16 + index))
            }
        }
        guard !inUse.isEmpty else {
            throw ArchiveError.corrupt("BZIP2 블록에 사용 심볼이 없습니다.")
        }
        // 심볼 0=RUNA, 1=RUNB, 2...nInUse=MTF 인덱스+1, nInUse+1=EOB.
        let alphaSize = inUse.count + 2
        let endOfBlock = inUse.count + 1

        let groupCount = try Int(reader.readBits(3))
        guard (2 ... 6).contains(groupCount) else {
            throw ArchiveError.corrupt("BZIP2 Huffman 그룹 수가 범위를 벗어났습니다.")
        }
        let selectorCount = try Int(reader.readBits(15))
        guard selectorCount >= 1 else {
            throw ArchiveError.corrupt("BZIP2 셀렉터 수가 올바르지 않습니다.")
        }
        var selectorMtf = Array(0 ..< groupCount)
        var selectors: [Int] = []
        selectors.reserveCapacity(selectorCount)
        for _ in 0 ..< selectorCount {
            var index = 0
            while try reader.readBit() == 1 {
                index += 1
                guard index < groupCount else {
                    throw ArchiveError.corrupt("BZIP2 셀렉터가 범위를 벗어났습니다.")
                }
            }
            let group = selectorMtf[index]
            selectorMtf.remove(at: index)
            selectorMtf.insert(group, at: 0)
            selectors.append(group)
        }

        var tables: [HuffmanTable] = []
        for _ in 0 ..< groupCount {
            var lengths = [Int](repeating: 0, count: alphaSize)
            var current = try Int(reader.readBits(5))
            for symbol in 0 ..< alphaSize {
                while true {
                    guard (1 ... 20).contains(current) else {
                        throw ArchiveError.corrupt(
                            "BZIP2 Huffman 코드 길이가 범위를 벗어났습니다."
                        )
                    }
                    if try reader.readBit() == 0 { break }
                    current += try reader.readBit() == 0 ? 1 : -1
                }
                lengths[symbol] = current
            }
            try tables.append(HuffmanTable(lengths: lengths))
        }

        // Huffman 심볼을 풀어 BWT 변환된 블록 바이트를 만든다.
        var source = SymbolSource(tables: tables, selectors: selectors)
        var mtf = inUse
        var block: [UInt8] = []
        block.reserveCapacity(blockSize)
        var symbol = try source.next(reader: &reader)
        while symbol != endOfBlock {
            if symbol == 0 || symbol == 1 {
                // RUNA/RUNB: 이진 가중치로 MTF 맨 앞 바이트의 반복 횟수를 읽는다.
                var runLength = 0
                var weight = 1
                while symbol == 0 || symbol == 1 {
                    runLength += (symbol + 1) * weight
                    guard runLength <= blockSize else {
                        throw ArchiveError.corrupt(
                            "BZIP2 런 길이가 블록 크기를 초과했습니다."
                        )
                    }
                    weight *= 2
                    symbol = try source.next(reader: &reader)
                }
                guard block.count + runLength <= blockSize else {
                    throw ArchiveError.corrupt(
                        "BZIP2 블록 크기가 헤더 상한을 초과했습니다."
                    )
                }
                block.append(
                    contentsOf: repeatElement(mtf[0], count: runLength)
                )
            } else {
                let byte = mtf[symbol - 1]
                mtf.remove(at: symbol - 1)
                mtf.insert(byte, at: 0)
                guard block.count < blockSize else {
                    throw ArchiveError.corrupt(
                        "BZIP2 블록 크기가 헤더 상한을 초과했습니다."
                    )
                }
                block.append(byte)
                symbol = try source.next(reader: &reader)
            }
        }

        return try inverseBWTAndRLE(block: block, origPtr: origPtr)
    }

    /// BWT 역변환과 1단계 RLE 해제를 함께 수행한다.
    /// 같은 바이트가 4번 연속되면 다음 바이트가 추가 반복 횟수다.
    private func inverseBWTAndRLE(block: [UInt8], origPtr: Int) throws -> [UInt8] {
        guard origPtr < block.count || (block.isEmpty && origPtr == 0) else {
            throw ArchiveError.corrupt("BZIP2 원본 포인터가 범위를 벗어났습니다.")
        }
        if block.isEmpty { return [] }

        var counts = [Int](repeating: 0, count: 256)
        for byte in block {
            counts[Int(byte)] += 1
        }
        var nextPosition = [Int](repeating: 0, count: 256)
        var sum = 0
        for index in 0 ..< 256 {
            nextPosition[index] = sum
            sum += counts[index]
        }
        var transform = [Int](repeating: 0, count: block.count)
        for (index, byte) in block.enumerated() {
            transform[nextPosition[Int(byte)]] = index
            nextPosition[Int(byte)] += 1
        }

        let remainingLimit = maxOutputBytes - outputByteCount
        var result: [UInt8] = []
        var lastByte: UInt8?
        var runCount = 0
        var expectingRepeatCount = false
        var position = transform[origPtr]
        for _ in 0 ..< block.count {
            let byte = block[position]
            position = transform[position]
            if expectingRepeatCount {
                guard let repeated = lastByte else {
                    throw ArchiveError.corrupt("BZIP2 RLE 상태가 올바르지 않습니다.")
                }
                let extra = Int(byte)
                guard result.count + extra <= remainingLimit else {
                    throw ArchiveError.outputTooLarge(limitBytes: maxOutputBytes)
                }
                result.append(contentsOf: repeatElement(repeated, count: extra))
                expectingRepeatCount = false
                lastByte = nil
                runCount = 0
                continue
            }
            guard result.count < remainingLimit else {
                throw ArchiveError.outputTooLarge(limitBytes: maxOutputBytes)
            }
            result.append(byte)
            if byte == lastByte {
                runCount += 1
            } else {
                lastByte = byte
                runCount = 1
            }
            if runCount == 4 {
                expectingRepeatCount = true
            }
        }
        guard !expectingRepeatCount else {
            throw ArchiveError.corrupt("BZIP2 RLE 반복 횟수가 없습니다.")
        }
        return result
    }
}

// swiftlint:enable cyclomatic_complexity function_body_length
