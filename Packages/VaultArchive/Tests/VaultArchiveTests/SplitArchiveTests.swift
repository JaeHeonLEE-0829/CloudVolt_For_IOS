// swiftlint:disable function_body_length type_body_length
import Foundation
import VaultArchive
import XCTest

final class SplitArchiveTests: XCTestCase {
    // MARK: - 인식·완성도 판정

    func testGroupingRecognizesMorePatterns() {
        let sets = ArchiveSplitSet.group(fileNames: [
            "data.tar.gz.001", "data.tar.gz.002",
            "disk.xz.001", "disk.xz.002",
            "movie.7z.001", "movie.7z.1000",
            "raw.001", "raw.002",
            "pad.part01.rar", "pad.part03.rar",
        ])
        XCTAssertEqual(sets.count, 5)

        let tarGzip = sets.first { $0.baseName == "data" }
        XCTAssertEqual(tarGzip?.format, .tarGzip)
        XCTAssertEqual(tarGzip?.archiveFileName, "data.tar.gz")
        XCTAssertEqual(tarGzip?.isComplete, true)
        XCTAssertEqual(tarGzip?.isExtractableByBuiltInEngine, true)

        let xz = sets.first { $0.baseName == "disk" }
        XCTAssertEqual(xz?.format, .xz)
        XCTAssertEqual(xz?.isComplete, true)
        XCTAssertEqual(xz?.isExtractableByBuiltInEngine, false)
        XCTAssertTrue(xz?.guidanceMessage.contains("XZ 형식은 아직 해제를 지원하지 않지만") == true)

        // 1000번 파트가 있으면 중간 누락이 대량으로 보고된다.
        let movie = sets.first { $0.baseName == "movie" }
        XCTAssertEqual(movie?.missingIndices.count, 998)
        XCTAssertEqual(movie?.missingFileNames.first, "movie.7z.002")
        XCTAssertEqual(movie?.isComplete, false)

        let raw = sets.first { $0.baseName == "raw" }
        XCTAssertEqual(raw?.format, .unknown)
        XCTAssertEqual(raw?.isExtractableByBuiltInEngine, true)
        XCTAssertTrue(raw?.guidanceMessage.contains("파일 내용을 보고 판정") == true)

        // part01처럼 자리수를 맞춘 세트는 빠진 이름도 같은 폭으로 안내한다.
        let pad = sets.first { $0.baseName == "pad" }
        XCTAssertEqual(pad?.missingFileNames, ["pad.part02.rar"])
        XCTAssertTrue(pad?.guidanceMessage.contains("pad.part02.rar") == true)
    }

    func testGroupingDuplicateAndInvalidParts() {
        let sets = ArchiveSplitSet.group(fileNames: [
            "dup.zip.001", "dup.ZIP.001", "dup.zip.002",
            "dup.zip.002", // 같은 파일명 반복은 중복 파트가 아니다.
            "zero.zip.000", "zero.zip.001",
            "game.part1.rar", "game.part01.rar",
        ])
        let dup = sets.first { $0.baseName == "dup" }
        XCTAssertEqual(dup?.duplicateIndices, [1])
        XCTAssertEqual(dup?.duplicateFileNames.count, 2)
        XCTAssertEqual(dup?.isComplete, false)
        XCTAssertTrue(dup?.issues.contains(.duplicateParts) == true)
        XCTAssertTrue(dup?.guidanceMessage.contains("같은 번호의 파트가 여러 개") == true)

        let zero = sets.first { $0.baseName == "zero" }
        XCTAssertEqual(zero?.invalidFileNames, ["zero.zip.000"])
        XCTAssertEqual(zero?.isComplete, false)
        XCTAssertTrue(zero?.issues.contains(.invalidParts) == true)

        let game = sets.first { $0.baseName == "game" }
        XCTAssertEqual(game?.duplicateIndices, [1])
    }

    func testGuidanceForCompleteAndMissingSets() {
        let complete = ArchiveSplitSet.group(fileNames: [
            "backup.zip.001", "backup.zip.002",
        ]).first
        XCTAssertEqual(complete?.isComplete, true)
        XCTAssertTrue(complete?.guidanceMessage.contains("누락이 없습니다") == true)
        XCTAssertTrue(complete?.guidanceMessage.contains("마지막 파트가 더 있는지는") == true)

        let spanned = ArchiveSplitSet.group(fileNames: ["a.z01", "a.zip"]).first
        XCTAssertTrue(spanned?.guidanceMessage.contains("세트가 완성됐습니다") == true)

        let missing = ArchiveSplitSet.group(fileNames: [
            "movie.7z.001", "movie.7z.003",
        ]).first
        XCTAssertTrue(missing?.issues.contains(.missingParts) == true)
        XCTAssertTrue(missing?.guidanceMessage.contains("movie.7z.002") == true)
        XCTAssertTrue(missing?.guidanceMessage.contains("같은 폴더에 넣은 뒤") == true)
        XCTAssertTrue(missing?.guidanceMessage.contains("7z 형식은 아직 해제를 지원하지 않지만") == true)
    }

    func testDetectorSplitSuffixes() {
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.tar.gz.001", data: Data()),
            .tarGzip
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.xz.002", data: Data()),
            .xz
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.7z.1000", data: Data()),
            .sevenZip
        )
    }

    // MARK: - ZIP 번호 접미사 결합 해제

    func testNumberedZipSplitCombineAndExtract() throws {
        let archive = Self.makeStoredZip(entries: [
            (name: "폴더/메모.txt", data: Data("분할 메모".utf8)),
            (name: "hello.txt", data: Data("hello split".utf8)),
        ])
        let chunks = Self.split(archive, sizes: [17, 53])
        let names = ["backup.zip.001", "backup.zip.002", "backup.zip.003"]
        let set = try XCTUnwrap(ArchiveSplitSet.group(fileNames: names).first)
        var partData: [String: Data] = [:]
        for (name, chunk) in zip(names, chunks) {
            partData[name] = chunk
        }

        let reader = ArchiveReader()
        let entries = try reader.listEntries(splitSet: set, partData: partData)
        XCTAssertEqual(entries.map(\.path), ["폴더/메모.txt", "hello.txt"])
        XCTAssertEqual(
            try reader.extractEntry(
                splitSet: set, partData: partData, entryPath: "hello.txt"
            ),
            Data("hello split".utf8)
        )

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let written = try reader.extractAll(
            splitSet: set, partData: partData, to: destination
        )
        XCTAssertEqual(written.count, 2)
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("폴더/메모.txt")),
            Data("분할 메모".utf8)
        )
    }

    func testSplitZipSlipAndOutputLimitStillApply() throws {
        let evil = Self.makeStoredZip(entries: [
            (name: "../evil.txt", data: Data("evil".utf8)),
        ])
        let chunks = Self.split(evil, sizes: [31])
        let names = ["evil.zip.001", "evil.zip.002"]
        let set = try XCTUnwrap(ArchiveSplitSet.group(fileNames: names).first)
        let partData = Dictionary(uniqueKeysWithValues: zip(names, chunks))

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        XCTAssertThrowsError(
            try ArchiveReader().extractAll(
                splitSet: set, partData: partData, to: destination
            )
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .unsafePath("../evil.txt"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))

        let big = Self.makeStoredZip(entries: [
            (name: "big.txt", data: Data(repeating: 0x61, count: 100)),
        ])
        let bigChunks = Self.split(big, sizes: [40])
        let bigNames = ["big.zip.001", "big.zip.002"]
        let bigSet = try XCTUnwrap(ArchiveSplitSet.group(fileNames: bigNames).first)
        let bigPartData = Dictionary(uniqueKeysWithValues: zip(bigNames, bigChunks))
        XCTAssertThrowsError(
            try ArchiveReader(maxOutputBytes: 10).extractEntry(
                splitSet: bigSet, partData: bigPartData, entryPath: "big.txt"
            )
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .outputTooLarge(limitBytes: 10))
        }
    }

    func testUnknownSuffixSetDetectedByMagicAfterCombine() throws {
        let archive = Self.makeStoredZip(entries: [
            (name: "a.txt", data: Data("magic".utf8)),
        ])
        let chunks = Self.split(archive, sizes: [23])
        let names = ["raw.001", "raw.002"]
        let set = try XCTUnwrap(ArchiveSplitSet.group(fileNames: names).first)
        let partData = Dictionary(uniqueKeysWithValues: zip(names, chunks))
        XCTAssertEqual(
            try ArchiveReader().extractEntry(
                splitSet: set, partData: partData, entryPath: "a.txt"
            ),
            Data("magic".utf8)
        )
    }

    func testNumberedGzipSplitCombine() throws {
        let payload = Data("gzip split payload".utf8)
        let gzip = Self.makeStoredGzip(payload: payload)
        let chunks = Self.split(gzip, sizes: [11])
        let names = ["note.txt.gz.001", "note.txt.gz.002"]
        let set = try XCTUnwrap(ArchiveSplitSet.group(fileNames: names).first)
        XCTAssertEqual(set.format, .gzip)
        let partData = Dictionary(uniqueKeysWithValues: zip(names, chunks))
        let entries = try ArchiveReader().listEntries(splitSet: set, partData: partData)
        XCTAssertEqual(entries.map(\.path), ["note.txt"])
        XCTAssertEqual(
            try ArchiveReader().extractEntry(
                splitSet: set, partData: partData, entryPath: "note.txt"
            ),
            payload
        )
    }

    // MARK: - 스팬 ZIP 결합 해제

    func testSpannedZipCombineAndExtract() throws {
        let (names, partData) = Self.makeSpannedZipParts(entries: [
            (name: "a.txt", data: Data(repeating: 0x61, count: 100)),
            (name: "b.txt", data: Data(repeating: 0x62, count: 100)),
        ], splitPoints: [120, 260])
        XCTAssertEqual(names, ["span.z01", "span.z02", "span.zip"])
        let set = try XCTUnwrap(ArchiveSplitSet.group(fileNames: names).first)
        XCTAssertEqual(set.style, .spannedZip)
        XCTAssertEqual(set.isComplete, true)
        XCTAssertEqual(set.isExtractableByBuiltInEngine, true)

        let reader = ArchiveReader()
        XCTAssertEqual(
            try reader.listEntries(splitSet: set, partData: partData).map(\.path),
            ["a.txt", "b.txt"]
        )
        XCTAssertEqual(
            try reader.extractEntry(
                splitSet: set, partData: partData, entryPath: "b.txt"
            ),
            Data(repeating: 0x62, count: 100)
        )
    }

    func testSpannedZipMissingFinalPart() throws {
        let set = try XCTUnwrap(
            ArchiveSplitSet.group(fileNames: ["span.z01", "span.z02"]).first
        )
        XCTAssertThrowsError(
            try ArchiveReader().listEntries(
                splitSet: set,
                partData: ["span.z01": Data([1]), "span.z02": Data([2])]
            )
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError,
                .incompleteSplitSet(missingFileNames: ["span.zip"])
            )
        }
    }

    // MARK: - 오류 경로

    func testCombineErrors() throws {
        let reader = ArchiveReader()

        let incomplete = try XCTUnwrap(ArchiveSplitSet.group(fileNames: [
            "a.zip.001", "a.zip.003",
        ]).first)
        XCTAssertThrowsError(
            try reader.listEntries(
                splitSet: incomplete,
                partData: ["a.zip.001": Data(), "a.zip.003": Data()]
            )
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError,
                .incompleteSplitSet(missingFileNames: ["a.zip.002"])
            )
        }

        let complete = try XCTUnwrap(ArchiveSplitSet.group(fileNames: [
            "a.zip.001", "a.zip.002",
        ]).first)
        XCTAssertThrowsError(
            try reader.listEntries(
                splitSet: complete, partData: ["a.zip.001": Data([0x50])]
            )
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError,
                .splitPartDataMissing(fileName: "a.zip.002")
            )
        }
        XCTAssertThrowsError(
            try ArchiveSplitCombiner.combine(
                set: complete,
                partData: ["a.zip.001": Data(count: 10), "a.zip.002": Data(count: 10)],
                maxCombinedBytes: 15
            )
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError, .splitSetTooLarge(limitBytes: 15)
            )
        }

        let duplicate = try XCTUnwrap(ArchiveSplitSet.group(fileNames: [
            "a.zip.001", "a.ZIP.001",
        ]).first)
        XCTAssertThrowsError(
            try ArchiveSplitCombiner.combine(set: duplicate, partData: [:])
        ) { error in
            guard case .duplicateSplitParts = error as? ArchiveError else {
                return XCTFail("duplicateSplitParts가 아닙니다: \(error)")
            }
        }

        let invalid = try XCTUnwrap(ArchiveSplitSet.group(fileNames: [
            "a.zip.000", "a.zip.001",
        ]).first)
        XCTAssertThrowsError(
            try ArchiveSplitCombiner.combine(set: invalid, partData: [:])
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError,
                .invalidSplitParts(fileNames: ["a.zip.000"])
            )
        }
    }

    func testUnsupportedFormatSetRecognizedButNotExtracted() throws {
        let reader = ArchiveReader()
        for (names, format) in [
            (["m.7z.001", "m.7z.002"], ArchiveFormat.sevenZip),
            (["g.part1.rar", "g.part2.rar"], ArchiveFormat.rar),
            (["o.rar", "o.r00"], ArchiveFormat.rar),
            (["d.xz.001", "d.xz.002"], ArchiveFormat.xz),
        ] {
            let set = try XCTUnwrap(ArchiveSplitSet.group(fileNames: names).first)
            XCTAssertEqual(set.format, format)
            XCTAssertEqual(set.isComplete, true)
            XCTAssertEqual(set.isExtractableByBuiltInEngine, false)
            XCTAssertThrowsError(
                try reader.listEntries(
                    splitSet: set,
                    partData: Dictionary(
                        uniqueKeysWithValues: names.map { ($0, Data([0])) }
                    )
                )
            ) { error in
                XCTAssertEqual(
                    error as? ArchiveError, .unsupportedFormat(format)
                )
            }
        }

        // 미지원 형식이라도 누락 파트 안내가 먼저 나온다.
        let incomplete = try XCTUnwrap(ArchiveSplitSet.group(fileNames: [
            "m.7z.001", "m.7z.003",
        ]).first)
        XCTAssertThrowsError(
            try reader.listEntries(splitSet: incomplete, partData: [:])
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError,
                .incompleteSplitSet(missingFileNames: ["m.7z.002"])
            )
        }
    }

    // MARK: - 픽스처 도우미

    private static func split(_ data: Data, sizes: [Int]) -> [Data] {
        var chunks: [Data] = []
        var offset = 0
        for size in sizes {
            chunks.append(data.subdata(in: offset ..< (offset + size)))
            offset += size
        }
        chunks.append(data.subdata(in: offset ..< data.count))
        return chunks
    }

    private static func makeStoredZip(
        entries: [(name: String, data: Data)]
    ) -> Data {
        var output = Data()
        var central = Data()
        for entry in entries {
            let nameBytes = Array(entry.name.utf8)
            let crc = ArchiveCRC32.checksum(entry.data)
            let localOffset = output.count
            output.appendLE(UInt32(0x0403_4B50))
            output.appendLE(UInt16(20))
            output.appendLE(UInt16(0x0800)) // UTF-8 파일명
            output.appendLE(UInt16(0)) // store
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0x21))
            output.appendLE(crc)
            output.appendLE(UInt32(entry.data.count))
            output.appendLE(UInt32(entry.data.count))
            output.appendLE(UInt16(nameBytes.count))
            output.appendLE(UInt16(0))
            output.append(contentsOf: nameBytes)
            output.append(entry.data)

            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(UInt32(entry.data.count))
            central.appendLE(UInt32(entry.data.count))
            central.appendLE(UInt16(nameBytes.count))
            central.appendLE(UInt16(0)) // extra
            central.appendLE(UInt16(0)) // comment
            central.appendLE(UInt16(0)) // disk start
            central.appendLE(UInt16(0)) // internal attrs
            central.appendLE(UInt32(0o100644 << 16))
            central.appendLE(UInt32(localOffset))
            central.append(contentsOf: nameBytes)
        }
        let directoryOffset = output.count
        output.append(central)
        output.appendLE(UInt32(0x0605_4B50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt32(central.count))
        output.appendLE(UInt32(directoryOffset))
        output.appendLE(UInt16(0))
        return output
    }

    /// Info-ZIP 스팬 ZIP 구조(스패닝 서명 + 디스크 상대 오프셋)를
    /// 합성해 파트로 자른다.
    private static func makeSpannedZipParts(
        entries: [(name: String, data: Data)],
        splitPoints: [Int]
    ) -> (names: [String], partData: [String: Data]) {
        var bytes = [UInt8](Data([0x50, 0x4B, 0x07, 0x08]))
        bytes.append(contentsOf: makeStoredZip(entries: entries))

        var diskStarts = [0] + splitPoints
        let lastDisk = diskStarts.count - 1
        func disk(containing offset: Int) -> Int {
            var result = 0
            for (index, start) in diskStarts.enumerated() where offset >= start {
                result = index
            }
            return result
        }
        func readU16(_ offset: Int) -> Int {
            Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
        }
        func readU32(_ offset: Int) -> Int {
            Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
                | (Int(bytes[offset + 2]) << 16) | (Int(bytes[offset + 3]) << 24)
        }
        func writeU16(_ value: Int, at offset: Int) {
            bytes[offset] = UInt8(value & 0xFF)
            bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        }
        func writeU32(_ value: Int, at offset: Int) {
            for shift in 0 ..< 4 {
                bytes[offset + shift] = UInt8((value >> (8 * shift)) & 0xFF)
            }
        }

        let eocd = bytes.count - 22
        let directoryAbsolute = readU32(eocd + 16) + 4
        var cursor = directoryAbsolute
        for _ in entries {
            let localAbsolute = readU32(cursor + 42) + 4
            let localDisk = disk(containing: localAbsolute)
            writeU16(localDisk, at: cursor + 34)
            writeU32(localAbsolute - diskStarts[localDisk], at: cursor + 42)
            cursor += 46 + readU16(cursor + 28)
        }
        let directoryDisk = disk(containing: directoryAbsolute)
        writeU16(lastDisk, at: eocd + 4)
        writeU16(directoryDisk, at: eocd + 6)
        writeU32(directoryAbsolute - diskStarts[directoryDisk], at: eocd + 16)
        diskStarts.append(bytes.count)

        var names: [String] = []
        var partData: [String: Data] = [:]
        for diskIndex in 0 ... lastDisk {
            let name = diskIndex == lastDisk
                ? "span.zip"
                : String(format: "span.z%02d", diskIndex + 1)
            names.append(name)
            partData[name] = Data(
                bytes[diskStarts[diskIndex] ..< diskStarts[diskIndex + 1]]
            )
        }
        return (names, partData)
    }

    private static func makeStoredGzip(payload: Data) -> Data {
        var output = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0, 0xFF])
        // DEFLATE stored 블록(BFINAL=1).
        output.append(0x01)
        output.appendLE(UInt16(payload.count))
        output.appendLE(~UInt16(payload.count))
        output.append(payload)
        output.appendLE(ArchiveCRC32.checksum(payload))
        output.appendLE(UInt32(payload.count))
        return output
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendLE(_ value: UInt32) {
        for shift in 0 ..< 4 {
            append(UInt8((value >> (8 * shift)) & 0xFF))
        }
    }
}

// swiftlint:enable function_body_length type_body_length
