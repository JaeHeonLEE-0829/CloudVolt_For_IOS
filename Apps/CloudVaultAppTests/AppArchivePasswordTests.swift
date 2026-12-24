import Foundation
import VaultArchive
import VaultCore
import XCTest

/// 앱에서만 쓰는 CommonCrypto 경로를 확인합니다. 형식별 시험은 Linux에서 도는 VaultArchiveTests에 있습니다.
final class AppArchivePasswordTests: XCTestCase {
    func testAES256ZipOpensOnApplePlatforms() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("archive")
        try XCTUnwrap(Data(base64Encoded: Self.aes256, options: .ignoreUnknownCharacters)).write(to: url)
        let archive = try ArchiveFile(
            fileURL: url, fileName: "a.zip", workDirectory: directory, maxExpandedBytes: 1_000_000
        )
        let entries = try archive.entries(nameEncoding: .auto)
        XCTAssertNil(try archive.unlock(entries, password: "abc124"))
        let password = try XCTUnwrap(archive.unlock(entries, password: "abc123"))

        let plan = try ArchiveExtractPlanner.plan(archiveName: "a.zip", entries: entries.map(\.summary))
        let files = try await archive.stage(entries, plan: plan, in: directory, password: password)
        let lines = try XCTUnwrap(files["a/줄.txt"])
        XCTAssertEqual(
            try Data(contentsOf: directory.appendingPathComponent(lines.reference)),
            Data((1 ... 60).map { "같은 줄이 반복되는 내용 \($0)\n" }.joined().utf8)
        )
    }

    /// 7-Zip으로 만든 AES-256(AE-2) ZIP입니다.
    private static let aes256 = """
    UEsDBDMAAQBjAAAAIQAAAAAAHAAAAAAAAAAKACEAuvPGxMDPLnR4dHVwEgABFUaIiOu5iO2MjOydvC50eHQBmQcAAgBBRQMAAD72AAjrJUgg7nXp
    llX186prEF0wkPqD3Xx5SrdQSwMEMwABAGMAAAAhAAAAAADZAAAAowgAAAYAGwDB2S50eHR1cAwAAcAvCEzspIQudHh0AZkHAAIAQUUDCABXMRUq
    eMRTvyygsvXV9voDDI0nx8ATfjC4u3sE/8V4pGjqnR7hptFPi3F4BlRchKmZvm7xnDMeZt7exKejal6FjyQ4cDXjEtHHUIm23qsLqd4guK/23sau
    WLwPohxnMDLtdus9D84YWHxbNDuQv+lkqpxkXfVX59dfNubJQpT+NQnUtveTZ42zlaDbrjUCpWRr6dU4sl4wu6r9yrgumUIO3n3Kn45/T7O/1MM7
    08VFeczEZp+GUTy7hyFwk2oTJQjxeBQc9W2vYsTSEyL2N1OebqW/wGJ9i5/bUEsDBDMAAQBjAAAAIQAAAAAAMQAAABUAAAANACUAx9Gx2y+43rjw
    LnR4dHVwFgABfz+cL+2VnOq4gC/rqZTrqqgudHh0AZkHAAIAQUUDAACWi+Kvwt1DhMA0pDqC9C3+iQ6m0/OGIncqyx6GEPW9ehHORc2pt1x2usdG
    yiOhsfk2UEsBAj8AMwABAGMAAAAhAAAAAAAcAAAAAAAAAAoAIQAAAAAAAAAgAAAAAAAAALrzxsTAzy50eHR1cBIAARVGiIjruYjtjIzsnbwudHh0
    AZkHAAIAQUUDAABQSwECPwAzAAEAYwAAACEAAAAAANkAAACjCAAABgAbAAAAAAAAACAAAABlAAAAwdkudHh0dXAMAAHALwhM7KSELnR4dAGZBwAC
    AEFFAwgAUEsBAj8AMwABAGMAAAAhAAAAAAAxAAAAFQAAAA0AJQAAAAAAAAAgAAAAfQEAAMfRsdsvuN648C50eHR1cBYAAX8/nC/tlZzquIAv66mU
    66qoLnR4dAGZBwACAEFFAwAAUEsFBgAAAAADAAMACAEAAP4BAAAAAA==
    """
}
