// swiftlint:disable line_length
import Foundation
import VaultArchive
import XCTest

/// BZIP2/TAR.BZ2 테스트. 벡터는 python3 `bz2`/`tarfile` 모듈 산출물을
/// base64로 내장한 고정 더미 데이터다.
final class BZip2Tests: XCTestCase {
    // MARK: - BZip2 디컴프레서 벡터

    func testBZip2EmptyVector() throws {
        let compressed = try Self.base64Data("QlpoORdyRThQkAAAAAA=")
        XCTAssertEqual(try BZip2.decompress(compressed), Data())
    }

    func testBZip2RepeatedPatternVector() throws {
        let compressed = try Self.base64Data("QlpoOTFBWSZTWS31g5YABMP/////////////////////////////////////////////0AO+AAAAEkwAEwABMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEmAAmAAJgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAkwAEwABMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEmAAmAAJgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFKqqGQaDQ0AAmmAAAAAj0TaAAAABGARhoAAjAAAAAmAARgCYAAAAAAACYADk/2oxEmJEwBMCTEyYoTFSYsTBExcmMExkmNEwZMbJjhMdJhCY8THyZATISZETIyZITJSZMTJyZQTKSZUT+BMrJ/EmWEy0mXEy8mYEzEmZEzMmaEzUmbE3UlVnBM5JnRM7JnhM9JnxM/JoBNBJoRNDJohNFJoxNHJpBNJJpRPzowmFEwpMQE0smJUVWF0wn9CaaTDE04mnk1Amok1Impk1Qmqk1Ymrk1gmsk1omtk1wn9SVWvE18mwE2EmxE2MmyE2UmzE2cm0EwRKraSbUTDkqv7EwZNrJthNtJtxNvJuBNxJmJKrBEqtyJ/cn+CYiSq3Mm6E3Um7EwBKrDkwJKrHiVWGJgibuTeCbyTeib2TfCb6Tfib+TgCcCTgicGThCf5J/onCk4YnDk4gnEk4onFk4wnGk44nHk5AnIk5InJk5Qms8qTlScsTlycwTmSc0Tmyc4TnSc8TnydAToSdET/ZOjJ0hOlJ0xOnJ1BOpJ1ROrJ1hOtJ1xOvJ2BP+E/6TsSdkTsydoTtSdsTtydwTuSf+J3RO7J3hO9J3xO/J4BPBJ4RPDJ4hPFJ4xPHJ5BPJJ5RPLJ5hPNJ5xPPJ6BPRJ6RPTJ6hPVJ6xPXJ7BPZJ7RPbJ7hPdJ7xPfJ8BPhJ8RPjJ8hPlJ8xPnJ9BPpJ9RP/k+sn2E+0n3E+8n4E/En5E2ej8ydsT9CfqT9ifou5IpwoSBb6wcsA==")
        var expected = Data()
        for _ in 0 ..< 500 { expected.append(Data("CloudVault-".utf8)) }
        expected.append(Data(repeating: UInt8(ascii: "A"), count: 5_000))
        for _ in 0 ..< 20 { expected.append(Data((0 ... 255).map { UInt8($0) })) }
        XCTAssertEqual(try BZip2.decompress(compressed), expected)
    }

    func testBZip2PseudoRandomVector() throws {
        // python과 같은 LCG로 기대값을 재생성한다(압축이 거의 안 되는 데이터).
        let compressed = try Self.base64Data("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")
        var state: UInt64 = 123_456_789
        var expected = Data()
        for _ in 0 ..< 4_096 {
            state = (state &* 1_103_515_245 &+ 12_345) & 0x7FFF_FFFF
            expected.append(UInt8((state >> 16) & 0xFF))
        }
        XCTAssertEqual(try BZip2.decompress(compressed), expected)
    }

    func testBZip2KoreanTextVector() throws {
        let compressed = try Self.base64Data("QlpoOTFBWSZTWQRihdgAEMvX+QAQQAUIAAEAJASGAEZellVEIAFEAB4wAZgAGMJiaDBGIZGEwxhMTQYIxDIwmBSpFT9Ch6npH6kGT01H6Ue1MyLMi+RF9CL9EXQi9CLgRdyL1Iv4IvmReRF0ItSLyIsEX2EWpFqRdyLqRdSLwRbiLci7kX4Iuwi0EWgi0CLqIsEWRFsReCLQRZlIwRcSLgRciLIizIsEWBFxIuQi/5FsItCLQi3IsyLsRYIvgReCL/EW5FzIshFqRbEWxFuRbkW5F/SLYi4iLIi5kWBFmIsEWRFgRe4u5IpwoSAIxQuw")
        let line = "안녕하세요, CloudVault 압축 테스트입니다. 한글 텍스트도 잘 풀려야 합니다.\n"
        let expected = Data(String(repeating: line, count: 100).utf8)
        XCTAssertEqual(try BZip2.decompress(compressed), expected)
    }

    func testBZip2MultiBlockVector() throws {
        // compresslevel=1(블록 100KB)로 만든 250,000바이트라 블록이 3개다.
        // 블록 CRC와 전체(combined) CRC를 함께 검증한다.
        let compressed = try Self.base64Data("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")
        var expected = Data()
        expected.reserveCapacity(250_000)
        for index in 0 ..< 250_000 {
            expected.append(UInt8((index * 7 + index / 1_000) % 251))
        }
        XCTAssertEqual(try BZip2.decompress(compressed), expected)
    }

    func testBZip2ConcatenatedStreamsVector() throws {
        let compressed = try Self.base64Data("QlpoOTFBWSZTWU2tcK4AAHzRgAAQQAAjIhwAIABAUqg9TEIAYfIuIsRbReotItIsRbRYi2i4Rfi7kinChIJta4VwQlpoOTFBWSZTWdSUO9EAASvRgAAQQAAuA5wAIABAUqgaHqCBoGhpF0i0RdovUWIvEWIsRfIsRfItIvxdyRThQkNSUO9E")
        let expected = Data(
            (String(repeating: "first stream\n", count: 50)
                + String(repeating: "second stream\n", count: 50)).utf8
        )
        XCTAssertEqual(try BZip2.decompress(compressed), expected)
    }

    // MARK: - 손상 입력 / 출력 상한

    func testBZip2CorruptAndTruncatedInputs() throws {
        let compressed = try Self.base64Data("QlpoOTFBWSZTWS31g5YABMP/////////////////////////////////////////////0AO+AAAAEkwAEwABMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEmAAmAAJgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAkwAEwABMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEmAAmAAJgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFKqqGQaDQ0AAmmAAAAAj0TaAAAABGARhoAAjAAAAAmAARgCYAAAAAAACYADk/2oxEmJEwBMCTEyYoTFSYsTBExcmMExkmNEwZMbJjhMdJhCY8THyZATISZETIyZITJSZMTJyZQTKSZUT+BMrJ/EmWEy0mXEy8mYEzEmZEzMmaEzUmbE3UlVnBM5JnRM7JnhM9JnxM/JoBNBJoRNDJohNFJoxNHJpBNJJpRPzowmFEwpMQE0smJUVWF0wn9CaaTDE04mnk1Amok1Impk1Qmqk1Ymrk1gmsk1omtk1wn9SVWvE18mwE2EmxE2MmyE2UmzE2cm0EwRKraSbUTDkqv7EwZNrJthNtJtxNvJuBNxJmJKrBEqtyJ/cn+CYiSq3Mm6E3Um7EwBKrDkwJKrHiVWGJgibuTeCbyTeib2TfCb6Tfib+TgCcCTgicGThCf5J/onCk4YnDk4gnEk4onFk4wnGk44nHk5AnIk5InJk5Qms8qTlScsTlycwTmSc0Tmyc4TnSc8TnydAToSdET/ZOjJ0hOlJ0xOnJ1BOpJ1ROrJ1hOtJ1xOvJ2BP+E/6TsSdkTsydoTtSdsTtydwTuSf+J3RO7J3hO9J3xO/J4BPBJ4RPDJ4hPFJ4xPHJ5BPJJ5RPLJ5hPNJ5xPPJ6BPRJ6RPTJ6hPVJ6xPXJ7BPZJ7RPbJ7hPdJ7xPfJ8BPhJ8RPjJ8hPlJ8xPnJ9BPpJ9RP/k+sn2E+0n3E+8n4E/En5E2ej8ydsT9CfqT9ifou5IpwoSBb6wcsA==")

        // 잘린 입력
        XCTAssertThrowsError(
            try BZip2.decompress(Data(compressed.prefix(compressed.count / 2)))
        ) { error in
            XCTAssertTrue(error is ArchiveError, "ArchiveError가 필요합니다: \(error)")
        }
        XCTAssertThrowsError(try BZip2.decompress(Data("BZh9".utf8))) { error in
            guard case .truncated = error as? ArchiveError else {
                return XCTFail("truncated 오류가 필요합니다: \(error)")
            }
        }
        XCTAssertThrowsError(try BZip2.decompress(Data())) { error in
            guard case .truncated = error as? ArchiveError else {
                return XCTFail("truncated 오류가 필요합니다: \(error)")
            }
        }

        // 잘못된 서명/블록 크기 숫자
        XCTAssertThrowsError(try BZip2.decompress(Data("XXXX1234".utf8))) { error in
            guard case .corrupt = error as? ArchiveError else {
                return XCTFail("corrupt 오류가 필요합니다: \(error)")
            }
        }
        var badLevel = [UInt8](compressed)
        badLevel[3] = UInt8(ascii: "0")
        XCTAssertThrowsError(try BZip2.decompress(Data(badLevel))) { error in
            guard case .corrupt = error as? ArchiveError else {
                return XCTFail("corrupt 오류가 필요합니다: \(error)")
            }
        }

        // 블록 CRC 훼손(헤더 4바이트 + 블록 서명 6바이트 뒤가 CRC)
        var badCRC = [UInt8](compressed)
        badCRC[10] ^= 0xFF
        XCTAssertThrowsError(try BZip2.decompress(Data(badCRC))) { error in
            guard case .corrupt = error as? ArchiveError else {
                return XCTFail("corrupt 오류가 필요합니다: \(error)")
            }
        }

        // 본문 비트 훼손도 CRC/구조 검증에서 걸려야 한다.
        var badBody = [UInt8](compressed)
        badBody[badBody.count / 2] ^= 0xFF
        XCTAssertThrowsError(try BZip2.decompress(Data(badBody))) { error in
            XCTAssertTrue(error is ArchiveError, "ArchiveError가 필요합니다: \(error)")
        }

        // 스트림 뒤 쓰레기 바이트
        var trailing = compressed
        trailing.append(Data("garbage".utf8))
        XCTAssertThrowsError(try BZip2.decompress(trailing)) { error in
            XCTAssertTrue(error is ArchiveError, "ArchiveError가 필요합니다: \(error)")
        }
    }

    func testBZip2OutputLimit() throws {
        let compressed = try Self.base64Data("QlpoOTFBWSZTWS31g5YABMP/////////////////////////////////////////////0AO+AAAAEkwAEwABMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEmAAmAAJgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAkwAEwABMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEmAAmAAJgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFKqqGQaDQ0AAmmAAAAAj0TaAAAABGARhoAAjAAAAAmAARgCYAAAAAAACYADk/2oxEmJEwBMCTEyYoTFSYsTBExcmMExkmNEwZMbJjhMdJhCY8THyZATISZETIyZITJSZMTJyZQTKSZUT+BMrJ/EmWEy0mXEy8mYEzEmZEzMmaEzUmbE3UlVnBM5JnRM7JnhM9JnxM/JoBNBJoRNDJohNFJoxNHJpBNJJpRPzowmFEwpMQE0smJUVWF0wn9CaaTDE04mnk1Amok1Impk1Qmqk1Ymrk1gmsk1omtk1wn9SVWvE18mwE2EmxE2MmyE2UmzE2cm0EwRKraSbUTDkqv7EwZNrJthNtJtxNvJuBNxJmJKrBEqtyJ/cn+CYiSq3Mm6E3Um7EwBKrDkwJKrHiVWGJgibuTeCbyTeib2TfCb6Tfib+TgCcCTgicGThCf5J/onCk4YnDk4gnEk4onFk4wnGk44nHk5AnIk5InJk5Qms8qTlScsTlycwTmSc0Tmyc4TnSc8TnydAToSdET/ZOjJ0hOlJ0xOnJ1BOpJ1ROrJ1hOtJ1xOvJ2BP+E/6TsSdkTsydoTtSdsTtydwTuSf+J3RO7J3hO9J3xO/J4BPBJ4RPDJ4hPFJ4xPHJ5BPJJ5RPLJ5hPNJ5xPPJ6BPRJ6RPTJ6hPVJ6xPXJ7BPZJ7RPbJ7hPdJ7xPfJ8BPhJ8RPjJ8hPlJ8xPnJ9BPpJ9RP/k+sn2E+0n3E+8n4E/En5E2ej8ydsT9CfqT9ifou5IpwoSBb6wcsA==")
        XCTAssertThrowsError(
            try BZip2.decompress(compressed, maxOutputBytes: 100)
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .outputTooLarge(limitBytes: 100))
        }
        // 상한과 정확히 같으면 통과한다.
        let full = try BZip2.decompress(compressed)
        XCTAssertEqual(
            try BZip2.decompress(compressed, maxOutputBytes: full.count),
            full
        )
    }

    // MARK: - ArchiveReader 연동

    func testBZip2SupportedFormats() {
        XCTAssertTrue(ArchiveFormat.bzip2.isSupportedByBuiltInEngine)
        XCTAssertTrue(ArchiveFormat.tarBzip2.isSupportedByBuiltInEngine)
        XCTAssertFalse(ArchiveFormat.xz.isSupportedByBuiltInEngine)
        let supported = ArchiveReader().supportedFormats
        XCTAssertTrue(supported.contains(.bzip2))
        XCTAssertTrue(supported.contains(.tarBzip2))
    }

    func testArchiveReaderSingleBZip2() throws {
        let compressed = try Self.base64Data("QlpoOTFBWSZTWaEpp+YAANHQeQAQQAESSAQRBHAEAAAMIABwUNNMAAUqpppk02jSaE5JyTJME/E0E6J4J7JkmpMk9EwTBOidk7JknhME/i7kinChIUJTT8w=")
        let expected = Data(String(repeating: "메모 내용입니다.\n", count: 20).utf8)
        let reader = ArchiveReader()
        let entries = try reader.listEntries(data: compressed, fileName: "메모.txt.bz2")
        XCTAssertEqual(entries.map(\.path), ["메모.txt"])
        XCTAssertEqual(entries[0].size, UInt64(expected.count))
        XCTAssertEqual(entries[0].compressedSize, UInt64(compressed.count))
        XCTAssertEqual(
            try reader.extractEntry(
                data: compressed, fileName: "메모.txt.bz2", entryPath: "메모.txt"
            ),
            expected
        )

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("BZip2Tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }
        let written = try reader.extractAll(
            data: compressed, fileName: "메모.txt.bz2", to: destination
        )
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(try Data(contentsOf: written[0]), expected)
    }

    func testArchiveReaderTarBzip2() throws {
        // python tarfile(w:bz2) 산출물을 그대로 임베드.
        let tarBzip2 = try Self.base64Data("QlpoOTFBWSZTWVR4cHwAAMH/////////////////////////////////////////////wAKcAAASYACYAAmAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACTAATAAEwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAASYACYAAmAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVUhJiakep5TPKmYkNPRDTQYaT0BDQMTTTTEGRo0PSG1NA09TQ9J6h6mgaDTEDTEGQbUBoxNBoAAAAAyADTQMTJ6gyNNhX5LI2F5USKEVLVxiGyowgihFWS06F8UkISL3a4RpiCC0pSSEKYimG0ka1kULYUZPJ9AthtRbS3FOVBUlvNrNsNtLgW3biqLiXI283A3EuZuRdCcv8Vx3Q3U3Yupdi7l4KsvJu5WF6L2WdPfS/V1Zgs9f4I4s3QVcL7fsBIFTCIKmKEIVtbjaKEIUpNlps2OCOy3iTAyy03mbFKjKRR3JERkmzMETksmGDOAMIcCYU5nDFQn6nDkhJiDEnCHCnDHDmKMWYriDiTGHFHFmNOMONKXji4VpdDHHHnIFFyJFdS7GPK45IyByZyhypRwx3LFfGV9jP3wwCvNVkiVVTYJxzRaubLwTucLAyZzpJYliYTnieUlMc+WUMOXdKsoYWOMp1TCgTToSkmSmUJxQ6IxJ0Z0h0p0xlTpzqDV9UZY1mXLPMnWHWma687AtWaIpR2JHmzOGt7I7M7Q7Ul54yJnztjtzuDuS3aAp7MsCV3RbzuzvDvTvio78yhoTwDwTRFNozSHhFVpTwzxDxTxjTHjnkFzq/JPKPLPMNn8084889A9E9I9M9Q9U9Y9c9g9k9o9s9w909498+A+E+I+M+Q+U+Y05qD5z6D6T6j6z7D7T7j7z8DUn4mqPyOp/M0JH+hlj9T9jVmsMnkK6+aLWl6kweBNLizHn7muNefwUFoRZU15/J/R/Z/hsCYQhsTYn+n/GyP/F3JFOFCQVHhwfAA==")
        let reader = ArchiveReader()
        XCTAssertEqual(
            try reader.listEntries(data: tarBzip2, fileName: "real.tar.bz2").map(\.path),
            ["폴더/문서.txt", "data.bin"]
        )
        XCTAssertEqual(
            try reader.extractEntry(
                data: tarBzip2, fileName: "real.tar.bz2", entryPath: "폴더/문서.txt"
            ),
            Data("tar.bz2 내용입니다.".utf8)
        )
        XCTAssertEqual(
            try reader.extractEntry(
                data: tarBzip2, fileName: "real.tar.bz2", entryPath: "data.bin"
            ),
            Data((0 ..< 4).flatMap { _ in (0 ... 255).map { UInt8($0) } })
        )

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("BZip2Tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }
        let written = try reader.extractAll(
            data: tarBzip2, fileName: "real.tar.bz2", to: destination
        )
        XCTAssertEqual(written.count, 2)
    }

    func testArchiveReaderBZip2CorruptThrows() throws {
        let compressed = try Self.base64Data("QlpoOTFBWSZTWaEpp+YAANHQeQAQQAESSAQRBHAEAAAMIABwUNNMAAUqpppk02jSaE5JyTJME/E0E6J4J7JkmpMk9EwTBOidk7JknhME/i7kinChIUJTT8w=")
        XCTAssertThrowsError(
            try ArchiveReader().listEntries(
                data: Data(compressed.prefix(20)), fileName: "a.txt.bz2"
            )
        ) { error in
            XCTAssertTrue(error is ArchiveError, "ArchiveError가 필요합니다: \(error)")
        }
        // 출력 상한을 넘는 단일 파일 BZ2는 목록 단계에서 거부된다.
        XCTAssertThrowsError(
            try ArchiveReader(maxOutputBytes: 10).listEntries(
                data: compressed, fileName: "a.txt.bz2"
            )
        ) { error in
            XCTAssertEqual(error as? ArchiveError, .outputTooLarge(limitBytes: 10))
        }
    }

    private static func base64Data(_ base64: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: base64))
    }
}

// swiftlint:enable line_length
