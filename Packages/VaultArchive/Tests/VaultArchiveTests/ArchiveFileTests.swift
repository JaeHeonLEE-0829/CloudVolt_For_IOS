import Foundation
import VaultArchive
import VaultCore
import XCTest

final class ArchiveFileTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")
    private var staging: URL { directory.appendingPathComponent("staging") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// 1MiB 버퍼를 넘고 32KiB 창을 가로질러 참조하게 만든 내용.
    private var bigContents: Data {
        var value = 7
        var noise = Data()
        for _ in 0 ..< 300 {
            value = (value * 1_103_515_245 + 12_345) & 0x7FFF_FFFF
            noise.append(UInt8((value >> 16) & 0xFF))
        }
        let block = noise + Data(count: 29_700)
        return (0 ..< 45).reduce(into: Data()) { data, _ in data.append(block) }
    }

    private func open(_ base64: String, name: String, limit: Int = 10_000_000) throws -> ArchiveFile {
        let data = try XCTUnwrap(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
        let url = directory.appendingPathComponent("archive")
        try data.write(to: url)
        return try ArchiveFile(fileURL: url, fileName: name, workDirectory: directory, maxExpandedBytes: limit)
    }

    private func plan(_ entries: [ArchiveFile.Entry]) throws -> ArchiveExtractPlan {
        try ArchiveExtractPlanner.plan(archiveName: "묶음.zip", entries: entries.map(\.summary))
    }

    private func stagedNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
    }

    func testZipIsStagedWithChosenNameEncoding() async throws {
        let archive = try open(Self.zip, name: "묶음.zip")
        let entries = try archive.entries(nameEncoding: .cp949)
        XCTAssertEqual(entries.map(\.summary.path), ["큰파일.bin", "폴더/문서.txt"])

        let files = try await archive.stage(entries, plan: plan(entries), in: staging)
        let big = try XCTUnwrap(files["묶음/큰파일.bin"])
        let text = try XCTUnwrap(files["묶음/폴더/문서.txt"])
        XCTAssertEqual(big.name, "큰파일.bin")
        XCTAssertEqual(big.byteCount, Int64(bigContents.count))
        XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent(big.reference)), bigContents)
        XCTAssertEqual(
            try Data(contentsOf: staging.appendingPathComponent(text.reference)),
            Data("문서 내용".utf8)
        )
    }

    func testCompressedTarsAreStaged() async throws {
        for (base64, name) in [(Self.tarGzip, "묶음.tar.gz"), (Self.tarBzip2, "묶음.tar.bz2")] {
            let archive = try open(base64, name: name)
            let entries = try archive.entries(nameEncoding: .auto)
            XCTAssertEqual(entries.count, 2, name)
            let files = try await archive.stage(entries, plan: plan(entries), in: staging)
            let big = try XCTUnwrap(files.first { $0.key.hasSuffix("/big.bin") }?.value)
            XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent(big.reference)), bigContents)
            XCTAssertNotNil(files.first { $0.key.hasSuffix("/sub/a.txt") })
        }
    }

    func testDamagedEntryLeavesNoStagedFiles() async throws {
        var data = try XCTUnwrap(Data(base64Encoded: Self.zip, options: .ignoreUnknownCharacters))
        // 두 번째 항목의 저장된 내용만 바꿔, 첫 항목을 푼 뒤에 CRC가 어긋나게 한다.
        let range = try XCTUnwrap(data.range(of: Data("문서 내용".utf8)))
        data[range.lowerBound] ^= 0xFF
        let archive = try open(data.base64EncodedString(), name: "묶음.zip")
        let entries = try archive.entries(nameEncoding: .cp949)
        let plan = try plan(entries)
        do {
            _ = try await archive.stage(entries, plan: plan, in: staging)
            XCTFail("손상된 항목을 풀면 안 됩니다.")
        } catch {
            XCTAssertEqual(error as? ArchiveError, .crcMismatch(entryPath: "폴더/문서.txt"))
        }
        XCTAssertEqual(stagedNames(), [])
    }

    /// 크기를 작게 속인 압축 폭탄은 적힌 크기를 넘는 순간 멈춘다.
    func testEntryLargerThanDeclaredLeavesNoStagedFiles() async throws {
        var data = try XCTUnwrap(Data(base64Encoded: Self.zip, options: .ignoreUnknownCharacters))
        let header = try XCTUnwrap(data.range(of: Data([0x50, 0x4B, 0x01, 0x02])))
        let sizeOffset = header.lowerBound + 24
        data.replaceSubrange(sizeOffset ..< sizeOffset + 4, with: [0xE8, 0x03, 0x00, 0x00])
        let archive = try open(data.base64EncodedString(), name: "묶음.zip")
        let entries = try archive.entries(nameEncoding: .cp949)
        XCTAssertEqual(entries.first?.summary.uncompressedSize, 1_000)
        let plan = try plan(entries)
        do {
            _ = try await archive.stage(entries, plan: plan, in: staging)
            XCTFail("적힌 크기를 넘으면 멈춰야 합니다.")
        } catch {
            guard case .corrupt = error as? ArchiveError else {
                return XCTFail("corrupt가 아님: \(error)")
            }
        }
        XCTAssertEqual(stagedNames(), [])
    }

    func testTooManyEntriesIsRejected() throws {
        // 항목 10,001개를 적은 ZIP 끝 레코드.
        let record: [UInt8] = [0x50, 0x4B, 0x05, 0x06, 0, 0, 0, 0, 0x11, 0x27, 0x11, 0x27] + Array(repeating: 0, count: 10)
        let archive = try open(Data(record).base64EncodedString(), name: "묶음.zip")
        XCTAssertThrowsError(try archive.entries(nameEncoding: .auto)) { error in
            XCTAssertEqual(error as? ArchiveError, .tooManyEntries(limit: 10_000))
        }
    }

    func testCancelLeavesNoStagedFiles() async throws {
        let archive = try open(Self.zip, name: "묶음.zip")
        let entries = try archive.entries(nameEncoding: .cp949)
        let plan = try plan(entries)
        let staging = staging
        let task = Task {
            // 첫 파일을 다 푼 보고가 온 뒤에 취소된다.
            try await archive.stage(entries, plan: plan, in: staging) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await task.value
            XCTFail("취소되어야 합니다.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(stagedNames(), [])
    }

    func testExpandedSizeLimitAndUnsupportedFormat() throws {
        XCTAssertThrowsError(try open(Self.tarGzip, name: "묶음.tar.gz", limit: 1_000_000)) { error in
            XCTAssertEqual(error as? ArchiveError, .outputTooLarge(limitBytes: 1_000_000))
        }
        XCTAssertThrowsError(try open("N3q8rycc", name: "묶음.7z")) { error in
            XCTAssertEqual(error as? ArchiveError, .unsupportedFormat(.sevenZip))
        }
    }

    /// Python zipfile/tarfile로 만든 고정 입력. ZIP의 이름은 UTF-8 표시 없이 CP949로 적었다.
    private static let zip = """
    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
    rrytLnR4dFBLBQYAAAAAAgACAHMAAADIBwAAAAA=
    """

    private static let tarGzip = """
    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
    """

    private static let tarBzip2 = """
    QlpoOTFBWSZTWaEo1iIALnL///+J+W3f///tHZ/+r/P/P/2W/v7/LArF5fA33//3v/vuUAU8AAAAAACBoyGmQBkyaBoxDQ0yYmQy
    NBo0aZAGhkyMIYgyNGEyAABowTJoAAADQAIGjIaZAGTJoGjENDTJiZDI0GjRpkAaGTIwhiDI0YTIAAGjBMmgAAANAAgaMhpkAZMm
    gaMQ0NMmJkMjQaNGmQBoZMjCGIMjRhMgAAaMEyaAAAA0AAmqqRE2pP0U9TDRqb1TymamR5T00ZRk0ZMjyRk02o9E2SG1GI8ppk0a
    ZNpijyGp+qNNNM1HhI9Jm1JvUmNGpvSJtT0xPR6qIGjIaZAGTJoGjENDTJiZDI0GjRpkAaGTIwhiDI0YTIAAGjBMmgAAANABzLZ/
    g+dqtRZ2iwMBVUdxgoSTQIsaSopanVavvGhtWwV0GPYGCsaVRS7RF4SL2UWcnqItYi9pF0KLdIud5zCi/mi/Gixa89FiItQi9FFq
    kX8UWQi4KL76LdotKi8tFqUXAReWi+Ui0yL0kXnotwi2yLs0XhovzIsjeou/RdaixWo3iLdovsIsKL00XYovMRbxFw0XjIuCi6tF
    36LfIuSi2qLMRdvy/s7BFt8jvEWFFwkX4vjItxiWvRbK693vbYg0zBDB0/jeRixnHOa/oMGNjotqi7fX4GerO9gi9JF3CL5Gw+Pj
    ZaLQaHP51gxGiReEi3CLjIvARd8i5CL3UW3RfCiy0WzRcFF7KL0EX/kXSItyi7JFrEWkRbRFrkXRIsdFiovHRbRF3aLLRcdFpfUR
    eci+qixeqReAi36LyUXwItsi81FrEWNmIvBRbNF4qLONci02Ui62t9i/U0sLrudRb2FsEXmoslFrt7g7VF7aLCi36Ln+eosfMRe0
    i9ORYvoIuUiy0Xrotoi6VFoa5aLlosKLSNJ6vKRZTodNRdN/hFnOG5SLx0XSeQi/Ci46LLRd2i6hF9dFp0XCRb1FmouGi59FqUXA
    RclFo0WfResi7NFuUXJRchFnkWSi55FvkX50XcovMRZCLQIspF/BF7aLsUWkReUiykXERcJF6qLiIuIi4qL+qL2EWai2yL1kXGRc
    xFxUWSi99F0yLukXsIvvItEi+2i2KLjIveRdWi/4i8NFjot2i65FtUXwouai+BF2qLERapFrUWtRZ9FokWyRaBF9NFuUXbIuQi7J
    FxUWjRZCLkItOi91F1KLsEX7EXARatFmIvKRf7Rb9F4qLp0WFF8SLNRZiLdIshFxkXHRYUXJRf3RdUi5qLCi2SLJRfpRd6i2KL/q
    LWoupRZqL6SLeIuvRcpFy0X0EWai85F+9F+VF6KLqEWxRbpFmovEReJt0WC+0i7RFuUWSi0aLpUWUizyKlLmIuai06LmosKL/4u5
    IpwoSFCUaxEA
    """
}
