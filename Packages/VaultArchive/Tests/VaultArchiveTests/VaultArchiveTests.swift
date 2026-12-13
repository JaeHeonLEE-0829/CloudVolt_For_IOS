// swiftlint:disable file_length type_body_length function_body_length large_tuple line_length
import Foundation
import VaultArchive
import XCTest

final class VaultArchiveTests: XCTestCase {
    // MARK: - 경로 안전 / CRC

    func testArchivePathSafetyValidator() {
        let validator = ArchivePathSafetyValidator()
        XCTAssertTrue(validator.isSafeRelativePath("폴더/파일.txt"))
        XCTAssertTrue(validator.isSafeRelativePath("폴더/"))
        XCTAssertTrue(validator.isSafeRelativePath("./파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath("../파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath("폴더/../../파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath("/파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath("폴더\\파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath(""))
    }

    func testCRC32KnownVector() {
        XCTAssertEqual(ArchiveCRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(ArchiveCRC32.checksum(Data()), 0)
    }

    // MARK: - 포맷 탐지

    func testFormatDetectionByExtensionAndMagic() {
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.zip", data: Data()),
            .zip
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.tar.gz", data: Data()),
            .tarGzip
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.tgz", data: Data()),
            .tarGzip
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.zip.001", data: Data()),
            .zip
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.part2.rar", data: Data()),
            .rar
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.r00", data: Data()),
            .rar
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(fileName: "a.z01", data: Data()),
            .zip
        )
        // 매직 바이트가 확장자보다 우선한다.
        XCTAssertEqual(
            ArchiveFormatDetector.detect(
                fileName: "a.bin",
                data: Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00])
            ),
            .sevenZip
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(
                fileName: "a.bin",
                data: Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])
            ),
            .rar
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(
                fileName: "a.bin", data: Data("BZh9".utf8)
            ),
            .bzip2
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(
                fileName: "a.bin",
                data: Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00, 0x00])
            ),
            .xz
        )
        // GZIP 매직 + .tar.gz 확장자면 TAR.GZ로 본다.
        XCTAssertEqual(
            ArchiveFormatDetector.detect(
                fileName: "a.tar.gz", data: Data([0x1F, 0x8B, 0x08])
            ),
            .tarGzip
        )
        XCTAssertEqual(
            ArchiveFormatDetector.detect(
                fileName: "a.gz", data: Data([0x1F, 0x8B, 0x08])
            ),
            .gzip
        )
    }

    func testSplitSetGroupingAndMissingParts() {
        let sets = ArchiveSplitSet.group(fileNames: [
            "backup.zip.001", "backup.zip.003", "backup.zip.002",
            "movie.7z.001", "movie.7z.003",
            "game.part1.rar", "game.part3.rar",
            "old.rar", "old.r00", "old.r02",
            "span.z01", "span.z02",
            "readme.txt", "single.zip",
        ])
        XCTAssertEqual(sets.count, 5)

        let backup = sets.first { $0.baseName == "backup" }
        XCTAssertEqual(backup?.format, .zip)
        XCTAssertEqual(backup?.parts.map(\.index), [1, 2, 3])
        XCTAssertEqual(backup?.isComplete, true)

        let movie = sets.first { $0.baseName == "movie" }
        XCTAssertEqual(movie?.format, .sevenZip)
        XCTAssertEqual(movie?.missingIndices, [2])
        XCTAssertEqual(movie?.missingFileNames, ["movie.7z.002"])
        XCTAssertEqual(movie?.isComplete, false)

        let game = sets.first { $0.baseName == "game" }
        XCTAssertEqual(game?.missingFileNames, ["game.part2.rar"])

        let old = sets.first { $0.baseName == "old" }
        XCTAssertEqual(old?.parts.map(\.index), [1, 2, 4])
        XCTAssertEqual(old?.missingFileNames, ["old.r01"])

        let span = sets.first { $0.baseName == "span" }
        XCTAssertEqual(span?.missingFileNames, ["span.zip"])
        XCTAssertEqual(span?.isComplete, false)
    }

    func testSplitSetSpannedZipComplete() {
        let sets = ArchiveSplitSet.group(fileNames: ["a.z01", "a.zip"])
        XCTAssertEqual(sets.count, 1)
        XCTAssertEqual(sets.first?.isComplete, true)
        XCTAssertEqual(sets.first?.parts.last?.index, -1)
    }

    // MARK: - Inflate

    func testInflateStoredBlock() throws {
        let payload = Data("stored payload".utf8)
        let stream = Self.storedDeflate(payload)
        XCTAssertEqual(try Inflate.decompress(stream), payload)
    }

    func testInflateFixedHuffmanVector() throws {
        // python zlib raw DEFLATE(level 9)로 미리 생성한 벡터.
        let stream = Self.hexData(
            "f348cdc9c9d75170cec92f4d094b2ccd295154f0c021a40800"
        )
        let expected = Data("Hello, CloudVault! Hello, CloudVault! Hello!".utf8)
        XCTAssertEqual(try Inflate.decompress(stream), expected)
    }

    func testInflateDynamicHuffmanVector() throws {
        // python zlib raw DEFLATE(level 9)로 미리 생성한 벡터(dynamic Huffman).
        let stream = Self.hexData(
            "85d631ae5d451045d19c51bc21dcaaeeaeaa663820232c2c5b20100c1f02eb470fad139f6467ebcbe7af9f5ecf7ffbf1f5e7af9f5ebffff5f9e7df5e3ffdf1edefafaf5fbefdf37a7ef8f2fd10ef0ff171c8f787fc38acf787f571d8ef0ffbe370de1fcec7a1de1feae3d0ca1c655e64c683cc086446223316326323330e32a394d9ca1c655e64e683cc0c6466223317327323330f32b394d9ca1c655e64ae07992b90b912996b21736d64ae83cc55ca6c658e322f32f783cc1dc8dc89ccbd90b93732f741e62e65b63247991799e741e609649e44e659c83c1b99e720f394325b99a3cc8bcc7a905981cc4a64d642666d64d6416695325b99a3cc8bcc96825a0a6a29a8a5a096825a0a6a29a8a5a096825a0a1a2968a4a09182460a1a2968a4a09182460a1a2968a4a02b055d29e84a41570aba52d09582ae1474a5a02b055d28281e28281e28281e28281e28281e28281e28289e52662b7394090545404111505004141401054540411150504429b39539ca848222a1a0482828120a8a848222a1a0482828b294d9ca1c654241b1a0a05850502c28281614140b0a8a0505c52a65b632479950506c28283614141b0a8a0d05c58682624341b14b99adcc51261414070a8a0305c58182e2404171a0a03850509c52662b7394090545414151505014141405054541415150505429b39539ca94825a0a6a29a8a5a096825a0a6a29a8a5a096825a0a6a2968a4a09182460a1a2968a4a09182460a1a2968a4a09182ae1474a5a02b055d29e84a41570aba52d09582ae1474a1a07ca0a07ca0a07ca0a07ca0a07ca0a07ca0a07c4a99adcc512614940105654041195050061494010565404119a5cc56e628130aca848232a1a04c2828130aca848232a1a0cc52662b73940905e58282724141b9a0a05c50502e2828171494ab94d9ca1c654241b9a1a0dc50506e28283714941b0aca0d05e52e65b632479950501e28280f1494070aca0305e58182f24041794a99adcc512614940505654141595050161494050565414159a5cc56e628530a6a29a8a5a096825a0a6a29a8a5a096825a0a6a29a8a5a09182460a1a2968a4a09182460a1a2968a4a09182460aba52d09582ae1474a5a02b055d29e84a41570aba52d0fd5f05fd0b"
        )
        var expected = ""
        for index in 0 ..< 300 {
            expected += String(
                format: "line %04d: the quick brown fox %d\n", index, index % 7
            )
        }
        XCTAssertEqual(try Inflate.decompress(stream), Data(expected.utf8))
    }

    func testInflateOutputLimitAndCorruption() {
        let stream = Self.hexData(
            "f348cdc9c9d75170cec92f4d094b2ccd295154f0c021a40800"
        )
        XCTAssertThrowsError(
            try Inflate.decompress(stream, maxOutputBytes: 10)
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .outputTooLarge(limitBytes: 10))
        }
        XCTAssertThrowsError(try Inflate.decompress(Data([0x07]))) // 예약 블록
        XCTAssertThrowsError(try Inflate.decompress(Data(stream.prefix(5))))
    }

    // MARK: - ZIP

    func testZipStoreAndDeflateRoundTrip() throws {
        let deflateStream = Self.hexData(
            "f348cdc9c9d75170cec92f4d094b2ccd295154f0c021a40800"
        )
        let deflatePlain = Data("Hello, CloudVault! Hello, CloudVault! Hello!".utf8)
        let zip = Self.makeZip(entries: [
            .init(
                name: "폴더/",
                data: Data(),
                method: 0,
                flags: 0x0800,
                externalAttributes: 0o040755 << 16
            ),
            .init(
                name: "폴더/메모.txt",
                data: Data("메모 내용".utf8),
                method: 0,
                flags: 0x0800
            ),
            .init(
                name: "hello.txt",
                data: deflatePlain,
                method: 8,
                compressed: deflateStream
            ),
        ])
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: zip, fileName: "a.zip")
        XCTAssertEqual(entries.map(\.path), ["폴더/", "폴더/메모.txt", "hello.txt"])
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[1].size, UInt64(Data("메모 내용".utf8).count))
        XCTAssertFalse(entries[1].isEncrypted)
        XCTAssertEqual(
            try reader.extractEntry(data: zip, fileName: "a.zip", entryPath: "폴더/메모.txt"),
            Data("메모 내용".utf8)
        )
        XCTAssertEqual(
            try reader.extractEntry(data: zip, fileName: "a.zip", entryPath: "hello.txt"),
            deflatePlain
        )
    }

    func testZipDataDescriptorAndZip64Extra() throws {
        let zip = Self.makeZip(entries: [
            .init(
                name: "descriptor.txt",
                data: Data("디스크립터".utf8),
                method: 0,
                useDataDescriptor: true
            ),
            .init(
                name: "zip64.txt",
                data: Data("zip64".utf8),
                method: 0,
                useZip64Extra: true
            ),
        ])
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: zip, fileName: "a.zip")
        XCTAssertEqual(entries.map(\.size), [
            UInt64(Data("디스크립터".utf8).count), 5,
        ])
        XCTAssertEqual(
            try reader.extractEntry(data: zip, fileName: "a.zip", entryPath: "descriptor.txt"),
            Data("디스크립터".utf8)
        )
        XCTAssertEqual(
            try reader.extractEntry(data: zip, fileName: "a.zip", entryPath: "zip64.txt"),
            Data("zip64".utf8)
        )
    }

    func testZipCRCMismatch() throws {
        let zip = Self.makeZip(entries: [
            .init(
                name: "bad.txt",
                data: Data("내용".utf8),
                method: 0,
                crcOverride: 0xDEAD_BEEF
            ),
        ])
        XCTAssertThrowsError(
            try ArchiveReader().extractEntry(
                data: zip, fileName: "a.zip", entryPath: "bad.txt"
            )
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError, .crcMismatch(entryPath: "bad.txt")
            )
        }
    }

    func testZipEncryptedEntryRequiresPassword() throws {
        let zip = Self.makeZip(entries: [
            .init(
                name: "secret.txt",
                data: Data("비밀".utf8),
                method: 0,
                flags: 0x0001
            ),
            .init(
                name: "aes.txt",
                data: Data("aes".utf8),
                method: 99,
                flags: 0x0001,
                extra: Self.aesExtra()
            ),
        ])
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: zip, fileName: "a.zip")
        XCTAssertTrue(entries.allSatisfy(\.isEncrypted))
        for path in ["secret.txt", "aes.txt"] {
            XCTAssertThrowsError(
                try reader.extractEntry(data: zip, fileName: "a.zip", entryPath: path)
            ) { error in
                guard let archiveError = error as? ArchiveError,
                      case .passwordRequired = archiveError,
                      let description = archiveError.errorDescription
                else {
                    return XCTFail("passwordRequired 오류가 필요합니다: \(error)")
                }
                XCTAssertTrue(description.contains("비밀번호가 필요합니다"))
                XCTAssertTrue(description.contains("지원하지 않습니다"))
            }
        }
    }

    func testZipSymlinkListedAndBlocked() throws {
        let zip = Self.makeZip(entries: [
            .init(
                name: "link",
                data: Data("/etc/passwd".utf8),
                method: 0,
                externalAttributes: 0o120777 << 16
            ),
        ])
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: zip, fileName: "a.zip")
        XCTAssertTrue(entries[0].isSymlink)
        XCTAssertThrowsError(
            try reader.extractEntry(data: zip, fileName: "a.zip", entryPath: "link")
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .linkBlocked(entryPath: "link"))
        }
    }

    func testZipExtractAllWritesFilesAndRefusesOverwrite() throws {
        let zip = Self.makeZip(entries: [
            .init(
                name: "폴더/파일.txt",
                data: Data("내용".utf8),
                method: 0,
                flags: 0x0800
            ),
        ])
        let destination = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let reader = ArchiveReader()
        let written = try reader.extractAll(
            data: zip, fileName: "a.zip", to: destination
        )
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(
            try Data(contentsOf: written[0]), Data("내용".utf8)
        )
        // 기본 정책: 덮어쓰기 금지.
        XCTAssertThrowsError(
            try reader.extractAll(data: zip, fileName: "a.zip", to: destination)
        ) { error in
            guard case .alreadyExists = error as? ArchiveError else {
                return XCTFail("alreadyExists 오류가 필요합니다: \(error)")
            }
        }
        // 명시하면 덮어쓴다.
        XCTAssertEqual(
            try reader.extractAll(
                data: zip, fileName: "a.zip", to: destination, overwrite: true
            ).count,
            1
        )
    }

    func testZipSlipBlockedBeforeWriting() throws {
        let zip = Self.makeZip(entries: [
            .init(name: "good.txt", data: Data("ok".utf8), method: 0),
            .init(name: "../evil.txt", data: Data("evil".utf8), method: 0),
        ])
        let destination = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        XCTAssertThrowsError(
            try ArchiveReader().extractAll(
                data: zip, fileName: "a.zip", to: destination
            )
        ) { error in
            XCTAssertEqual(
                error as? ArchiveError, .unsafePath("../evil.txt")
            )
        }
        // 검증 단계에서 막히므로 앞 항목도 쓰이지 않는다.
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("good.txt").path
        ))
    }

    // MARK: - TAR / GZIP

    func testTarUstarPaxAndLongName() throws {
        let longName = String(repeating: "긴이름", count: 40) + ".txt"
        let tar = Self.makeTar(entries: [
            .init(name: "폴더/파일.txt", data: Data("tar 내용".utf8), typeFlag: "0"),
            .init(name: "링크", data: Data(), typeFlag: "2", linkName: "폴더/파일.txt"),
            .init(
                name: "pax-원본.txt",
                data: Data("pax".utf8),
                typeFlag: "0",
                paxPath: "pax-바뀐이름.txt"
            ),
            .init(
                name: "gnu-원본.txt",
                data: Data("gnu".utf8),
                typeFlag: "0",
                gnuLongName: longName
            ),
        ])
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: tar, fileName: "a.tar")
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(entries[0].path, "폴더/파일.txt")
        XCTAssertTrue(entries[1].isSymlink)
        XCTAssertEqual(entries[1].linkTarget, "폴더/파일.txt")
        XCTAssertEqual(entries[2].path, "pax-바뀐이름.txt")
        XCTAssertEqual(entries[3].path, longName)
        XCTAssertEqual(
            try reader.extractEntry(data: tar, fileName: "a.tar", entryPath: "폴더/파일.txt"),
            Data("tar 내용".utf8)
        )
        XCTAssertThrowsError(
            try reader.extractEntry(data: tar, fileName: "a.tar", entryPath: "링크")
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .linkBlocked(entryPath: "링크"))
        }
    }

    func testGzipVectorAndCRCVerification() throws {
        // python gzip 모듈로 미리 생성한 벡터(FNAME=hello.txt).
        let gzip = Self.hexData(
            "1f8b08080000000002ff68656c6c6f2e74787400f348cdc9c95748afca2c5028cf2fca49e1f218ac02009444bff3aa000000"
        )
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: gzip, fileName: "hello.txt.gz")
        XCTAssertEqual(entries.map(\.path), ["hello.txt"])
        XCTAssertEqual(
            try reader.extractEntry(data: gzip, fileName: "hello.txt.gz", entryPath: "hello.txt"),
            Data(String(repeating: "Hello gzip world\n", count: 10).utf8)
        )

        var corrupted = [UInt8](gzip)
        corrupted[corrupted.count - 8] ^= 0xFF // CRC 훼손
        XCTAssertThrowsError(
            try reader.listEntries(data: Data(corrupted), fileName: "hello.txt.gz")
        ) { error in
            guard case .crcMismatch = error as? ArchiveError else {
                return XCTFail("crcMismatch 오류가 필요합니다: \(error)")
            }
        }
    }

    func testTarGzipRoundTrip() throws {
        let tar = Self.makeTar(entries: [
            .init(name: "문서.txt", data: Data("tar.gz 내용".utf8), typeFlag: "0"),
        ])
        let gzip = Self.makeGzip(data: tar)
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: gzip, fileName: "a.tar.gz")
        XCTAssertEqual(entries.map(\.path), ["문서.txt"])
        XCTAssertEqual(
            try reader.extractEntry(data: gzip, fileName: "a.tar.gz", entryPath: "문서.txt"),
            Data("tar.gz 내용".utf8)
        )

        let destination = try Self.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: destination) }
        let written = try reader.extractAll(
            data: gzip, fileName: "a.tar.gz", to: destination
        )
        XCTAssertEqual(try Data(contentsOf: written[0]), Data("tar.gz 내용".utf8))
    }

    // MARK: - 미지원 포맷

    func testUnsupportedFormatsThrowKoreanError() {
        let cases: [(String, Data, ArchiveFormat)] = [
            ("a.7z", Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]), .sevenZip),
            ("a.rar", Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]), .rar),
            ("a.bz2", Data("BZh9".utf8), .bzip2),
            ("a.xz", Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00, 0x00]), .xz),
            ("a.tar.bz2", Data("BZh9".utf8), .tarBzip2),
        ]
        for (fileName, data, format) in cases {
            XCTAssertThrowsError(
                try ArchiveReader().listEntries(data: data, fileName: fileName)
            ) { error in
                XCTAssertEqual(
                    error as? ArchiveError, .unsupportedFormat(format)
                )
                XCTAssertTrue(
                    (error as? ArchiveError)?.errorDescription?
                        .contains("지원하지 않습니다") == true
                )
            }
        }
    }

    // MARK: - 인코딩

    func testCP949NameDecoding() throws {
        // "한글파일.txt"의 CP949 바이트.
        let bytes: [UInt8] = [
            0xC7, 0xD1, 0xB1, 0xDB, 0xC6, 0xC4, 0xC0, 0xCF,
        ] + Array(".txt".utf8)
        XCTAssertEqual(
            try ArchiveNameDecoder.decode(bytes: bytes, choice: .cp949),
            "한글파일.txt"
        )
        XCTAssertEqual(
            try ArchiveNameDecoder.decode(bytes: bytes, choice: .auto),
            "한글파일.txt"
        )
        XCTAssertThrowsError(
            try ArchiveNameDecoder.decode(bytes: [0xFF, 0xFF], choice: .cp949)
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .invalidNameEncoding)
        }
    }

    func testShiftJISNameDecoding() throws {
        // "日本語.txt"의 ShiftJIS(CP932) 바이트.
        let bytes: [UInt8] = [0x93, 0xFA, 0x96, 0x7B, 0x8C, 0xEA]
            + Array(".txt".utf8)
        XCTAssertEqual(
            try ArchiveNameDecoder.decode(bytes: bytes, choice: .shiftJIS),
            "日本語.txt"
        )
        XCTAssertEqual(
            try ArchiveNameDecoder.decode(bytes: bytes, choice: .auto),
            "日本語.txt"
        )
    }

    func testZipWithLegacyEncodedNames() throws {
        let cp949Name: [UInt8] = [0xC7, 0xD1, 0xB1, 0xDB] + Array(".txt".utf8)
        let zip = Self.makeZip(entries: [
            .init(nameBytes: cp949Name, data: Data("x".utf8), method: 0),
        ])
        let reader = ArchiveReader()
        XCTAssertEqual(
            try reader.listEntries(data: zip, fileName: "a.zip").map(\.path),
            ["한글.txt"]
        )
        XCTAssertEqual(
            try reader.listEntries(
                data: zip, fileName: "a.zip", nameEncoding: .cp949
            ).map(\.path),
            ["한글.txt"]
        )
        XCTAssertThrowsError(
            try reader.listEntries(
                data: zip, fileName: "a.zip", nameEncoding: .utf8
            )
        )
    }

    func testAutoEncodingFallbackIsLossyNotThrowing() throws {
        // 어느 인코딩으로도 읽을 수 없는 바이트는 auto에서 대체 문자로 폴백한다.
        let decoded = try ArchiveNameDecoder.decode(
            bytes: [0xFF, 0xFE, 0x2E, 0x74], choice: .auto
        )
        XCTAssertTrue(decoded.contains("\u{FFFD}"))
    }

    func testRealPythonZipAndTarGzipArchives() throws {
        // python zipfile(ZIP_DEFLATED)/tarfile(PAX, w:gz) 산출물을 그대로 임베드.
        let zip = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAgIAK2rjF3cuh+HJAAAAEwEAAARAAAA7Y+0642UL+usuOyEnC50eHR7073kzYI5ClWZBWmZOakKr5u2vJm1UuHNqOio6KjoqChJogBQSwMEFAAAAAgArauMXVjdXp8iAQAAAAgAAAgAAABkYXRhLmJpbmNgZGJmYWVj5+Dk4ubh5eMXEBQSFhEVE5eQlJKWkZWTV1BUUlZRVVPX0NTS1tHV0zcwNDI2MTUzt7C0sraxtbN3cHRydnF1c/fw9PL28fXzDwgMCg4JDQuPiIyKjomNi09ITEpOSU1Lz8jMys7JzcsvKCwqLiktK6+orKquqa2rb2hsam5pbWvv6Ozq7unt658wcdLkKVOnTZ8xc9bsOXPnzV+wcNHiJUuXLV+xctXqNWvXrd+wcdPmLVu3bd+xc9fuPXv37T9w8NDhI0ePHT9x8tTpM2fPnb9w8dLlK1evXb9x89btO3fv3X/w8NHjJ0+fPX/x8tXrN2/fvf/w8dPnL1+/ff/x89fvP3///WcY9f+o/0f9P+r/Uf+P+n8E+h8AUEsBAhQDFAAACAgArauMXdy6H4ckAAAATAQAABEAAAAAAAAAAAAAAIABAAAAAO2PtOuNlC/rrLjshJwudHh0UEsBAhQDFAAAAAgArauMXVjdXp8iAQAAAAgAAAgAAAAAAAAAAAAAAIABUwAAAGRhdGEuYmluUEsFBgAAAAACAAIAdQAAAJsBAAAAAA=="))
        let reader = ArchiveReader()
        XCTAssertEqual(
            try reader.listEntries(data: zip, fileName: "real.zip").map(\.path),
            ["폴더/문서.txt", "data.bin"]
        )
        XCTAssertEqual(
            try reader.extractEntry(data: zip, fileName: "real.zip", entryPath: "폴더/문서.txt"),
            Data(String(repeating: "실제 zipfile 내용 ", count: 50).utf8)
        )
        XCTAssertEqual(
            try reader.extractEntry(data: zip, fileName: "real.zip", entryPath: "data.bin"),
            Data((0 ..< 8).flatMap { _ in (0 ... 255).map { UInt8($0) } })
        )

        let tarGzip = try XCTUnwrap(Data(base64Encoded: "H4sIALe8HWsC/+3TPQrCMBiA4cyeIidoYvrjJHV09AoBKwoOUit0FjcRFyfp4OAiOHbwTq13sMVBHDpWkL7PkvAtHyS8jnLUaGLTcWSnUSxaod+aTq1d87nX8742fS1kKn5gs05sXK0X3WQCubLJfPg85sXhpIr7o9xlTpImPYEOCEMVhvV/t7ijjjrwvOb+jf/dvx4Y1xdS03/ryv21vGSyeoPZYhnJYpuX5xtZAAAAAAAAAAAAAAAA/I0X8Wnq8wAoAAA="))
        XCTAssertEqual(
            try reader.listEntries(data: tarGzip, fileName: "real.tar.gz").map(\.path),
            ["폴더/문서.txt"]
        )
        XCTAssertEqual(
            try reader.extractEntry(
                data: tarGzip, fileName: "real.tar.gz", entryPath: "폴더/문서.txt"
            ),
            Data("실제 tarfile 내용".utf8)
        )
    }

    // MARK: - 테스트용 아카이브 작성기

    private struct ZipTestEntry {
        var nameBytes: [UInt8]
        var data: Data
        var method: UInt16
        var compressed: Data?
        var flags: UInt16 = 0
        var externalAttributes: UInt32 = 0o100644 << 16
        var crcOverride: UInt32?
        var useDataDescriptor = false
        var useZip64Extra = false
        var extra: [UInt8] = []

        init(
            name: String,
            data: Data,
            method: UInt16,
            compressed: Data? = nil,
            flags: UInt16 = 0,
            externalAttributes: UInt32 = 0o100644 << 16,
            crcOverride: UInt32? = nil,
            useDataDescriptor: Bool = false,
            useZip64Extra: Bool = false,
            extra: [UInt8] = []
        ) {
            nameBytes = Array(name.utf8)
            self.data = data
            self.method = method
            self.compressed = compressed
            self.flags = flags
            self.externalAttributes = externalAttributes
            self.crcOverride = crcOverride
            self.useDataDescriptor = useDataDescriptor
            self.useZip64Extra = useZip64Extra
            self.extra = extra
        }

        init(nameBytes: [UInt8], data: Data, method: UInt16) {
            self.nameBytes = nameBytes
            self.data = data
            self.method = method
        }
    }

    private static func makeZip(entries: [ZipTestEntry]) -> Data {
        var output = Data()
        var central = Data()
        for entry in entries {
            let compressed = entry.compressed ?? entry.data
            let crc = entry.crcOverride ?? ArchiveCRC32.checksum(entry.data)
            let localOffset = output.count
            var flags = entry.flags
            if entry.useDataDescriptor { flags |= 0x0008 }

            // 로컬 헤더
            output.appendLE(UInt32(0x0403_4B50))
            output.appendLE(UInt16(45))
            output.appendLE(flags)
            output.appendLE(entry.method)
            output.appendLE(UInt16(0)) // 시간
            output.appendLE(UInt16(0x21)) // 날짜
            if entry.useDataDescriptor {
                output.appendLE(UInt32(0))
                output.appendLE(UInt32(0))
                output.appendLE(UInt32(0))
            } else {
                output.appendLE(crc)
                output.appendLE(UInt32(compressed.count))
                output.appendLE(UInt32(entry.data.count))
            }
            output.appendLE(UInt16(entry.nameBytes.count))
            output.appendLE(UInt16(entry.extra.count))
            output.append(contentsOf: entry.nameBytes)
            output.append(contentsOf: entry.extra)
            output.append(compressed)
            if entry.useDataDescriptor {
                output.appendLE(UInt32(0x0807_4B50))
                output.appendLE(crc)
                output.appendLE(UInt32(compressed.count))
                output.appendLE(UInt32(entry.data.count))
            }

            // 중앙 디렉터리
            var centralExtra = entry.extra
            var centralCompressed = UInt32(compressed.count)
            var centralSize = UInt32(entry.data.count)
            var centralOffset = UInt32(localOffset)
            if entry.useZip64Extra {
                var zip64 = Data()
                zip64.appendLE(UInt16(0x0001))
                zip64.appendLE(UInt16(24))
                zip64.appendLE(UInt64(entry.data.count))
                zip64.appendLE(UInt64(compressed.count))
                zip64.appendLE(UInt64(localOffset))
                centralExtra = [UInt8](zip64) + centralExtra
                centralCompressed = 0xFFFF_FFFF
                centralSize = 0xFFFF_FFFF
                centralOffset = 0xFFFF_FFFF
            }
            central.appendLE(UInt32(0x0201_4B50))
            central.appendLE(UInt16(45)) // 제작 버전
            central.appendLE(UInt16(45)) // 필요 버전
            central.appendLE(flags)
            central.appendLE(entry.method)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(centralCompressed)
            central.appendLE(centralSize)
            central.appendLE(UInt16(entry.nameBytes.count))
            central.appendLE(UInt16(centralExtra.count))
            central.appendLE(UInt16(0)) // 주석
            central.appendLE(UInt16(0)) // 디스크 시작
            central.appendLE(UInt16(0)) // 내부 속성
            central.appendLE(entry.externalAttributes)
            central.appendLE(centralOffset)
            central.append(contentsOf: entry.nameBytes)
            central.append(contentsOf: centralExtra)
        }
        let centralOffset = output.count
        output.append(central)
        output.appendLE(UInt32(0x0605_4B50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt32(central.count))
        output.appendLE(UInt32(centralOffset))
        output.appendLE(UInt16(0))
        return output
    }

    private static func aesExtra() -> [UInt8] {
        // WinZip AES extra(0x9901): 버전, 벤더, 강도, 실제 method.
        var extra = Data()
        extra.appendLE(UInt16(0x9901))
        extra.appendLE(UInt16(7))
        extra.appendLE(UInt16(2))
        extra.append(contentsOf: Array("AE".utf8))
        extra.append(3)
        extra.appendLE(UInt16(8))
        return [UInt8](extra)
    }

    private struct TarTestEntry {
        var name: String
        var data: Data
        var typeFlag: Character
        var linkName: String = ""
        var paxPath: String?
        var gnuLongName: String?
    }

    private static func makeTar(entries: [TarTestEntry]) -> Data {
        var output = Data()
        for entry in entries {
            if let paxPath = entry.paxPath {
                let record = "path=\(paxPath)\n"
                // 길이 필드 자체를 포함한 전체 길이 계산.
                var length = record.utf8.count + 2
                while String(length).count + 1 + record.utf8.count != length {
                    length = String(length).count + 1 + record.utf8.count
                }
                let paxData = Data("\(length) \(record)".utf8)
                output.append(tarHeader(
                    name: "./PaxHeaders/x", size: paxData.count, typeFlag: "x"
                ))
                output.append(padded512(paxData))
            }
            if let longName = entry.gnuLongName {
                let nameData = Data(longName.utf8) + Data([0])
                output.append(tarHeader(
                    name: "././@LongLink", size: nameData.count, typeFlag: "L"
                ))
                output.append(padded512(nameData))
            }
            output.append(tarHeader(
                name: entry.name, size: entry.data.count,
                typeFlag: entry.typeFlag, linkName: entry.linkName
            ))
            output.append(padded512(entry.data))
        }
        output.append(Data(count: 1_024))
        return output
    }

    private static func tarHeader(
        name: String,
        size: Int,
        typeFlag: Character,
        linkName: String = ""
    ) -> Data {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ string: String, at offset: Int, maxLength: Int) {
            for (index, byte) in Array(string.utf8).prefix(maxLength).enumerated() {
                header[offset + index] = byte
            }
        }
        put(name, at: 0, maxLength: 100)
        put("0000644\0", at: 100, maxLength: 8)
        put("0000000\0", at: 108, maxLength: 8)
        put("0000000\0", at: 116, maxLength: 8)
        put(String(format: "%011o\0", size), at: 124, maxLength: 12)
        put("00000000000\0", at: 136, maxLength: 12)
        header[156] = Array(String(typeFlag).utf8)[0]
        put(linkName, at: 157, maxLength: 100)
        put("ustar\0", at: 257, maxLength: 6)
        put("00", at: 263, maxLength: 2)
        for index in 148 ..< 156 { header[index] = UInt8(ascii: " ") }
        let checksum = header.reduce(0) { $0 + Int($1) }
        put(String(format: "%06o\0 ", checksum), at: 148, maxLength: 8)
        return Data(header)
    }

    private static func padded512(_ data: Data) -> Data {
        var output = data
        let remainder = data.count % 512
        if remainder != 0 {
            output.append(Data(count: 512 - remainder))
        }
        return output
    }

    private static func makeGzip(data: Data) -> Data {
        var output = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255])
        output.append(storedDeflate(data))
        output.appendLE(ArchiveCRC32.checksum(data))
        output.appendLE(UInt32(truncatingIfNeeded: data.count))
        return output
    }

    /// stored 블록만으로 DEFLATE 스트림을 만든다.
    private static func storedDeflate(_ data: Data) -> Data {
        var output = Data()
        var offset = 0
        repeat {
            let chunk = data[offset ..< min(offset + 65_535, data.count)]
            let isFinal = offset + chunk.count >= data.count
            output.append(isFinal ? 0x01 : 0x00)
            output.appendLE(UInt16(chunk.count))
            output.appendLE(~UInt16(chunk.count))
            output.append(chunk)
            offset += chunk.count
        } while offset < data.count
        return output
    }

    private static func hexData(_ hex: String) -> Data {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index ..< next], radix: 16) ?? 0)
            index = next
        }
        return Data(bytes)
    }

    private static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultArchiveTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true
        )
        return url
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        appendLE(UInt16(value & 0xFFFF))
        appendLE(UInt16(value >> 16))
    }

    mutating func appendLE(_ value: UInt64) {
        appendLE(UInt32(value & 0xFFFF_FFFF))
        appendLE(UInt32(value >> 32))
    }
}

// swiftlint:enable type_body_length function_body_length large_tuple line_length
