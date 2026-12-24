import Foundation
@testable import VaultArchive
import VaultCore
import XCTest

final class ZipEncryptionTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")
    private var staging: URL { directory.appendingPathComponent("staging") }

    private let memo = Data("비밀 메모예요.\n".utf8)
    private let lines = Data((1 ... 60).map { "같은 줄이 반복되는 내용 \($0)\n" }.joined().utf8)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func decode(_ base64: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
    }

    private func open(_ data: Data) throws -> (archive: ArchiveFile, entries: [ArchiveFile.Entry]) {
        let url = directory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        let archive = try ArchiveFile(
            fileURL: url, fileName: "묶음.zip", workDirectory: directory, maxExpandedBytes: 10_000_000
        )
        return try (archive, archive.entries(nameEncoding: .auto))
    }

    private func stage(
        _ archive: ArchiveFile,
        _ entries: [ArchiveFile.Entry],
        password: ArchivePassword?
    ) async throws -> [Data] {
        let plan = try ArchiveExtractPlanner.plan(archiveName: "묶음.zip", entries: entries.map(\.summary))
        let files = try await archive.stage(entries, plan: plan, in: staging, password: password)
        return try plan.entries.compactMap { files[$0.outputPath] }.map {
            try Data(contentsOf: staging.appendingPathComponent($0.reference))
        }
    }

    private func stagedNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
    }

    func testEncryptedZipsOpenWithTheRightPassword() async throws {
        let empty = Data()
        let samples = [
            (Self.cryptoUTF8, "비밀번호1", [memo, empty, lines]),
            (Self.cryptoCP949, "비밀번호1", [memo, empty, lines]),
            (Self.aes128, "abc123", [memo, empty, lines]),
            (Self.aes192, "abc123", [memo, empty]),
            (Self.aes256, "abc123", [memo, empty, lines]),
            (Self.aes256Version1, "비밀번호1", [memo, empty, lines]),
        ]
        for (index, (base64, password, contents)) in samples.enumerated() {
            let (archive, entries) = try open(decode(base64))
            XCTAssertNil(try archive.unlock(entries, password: "틀린 비밀번호"), "\(index)")
            XCTAssertNil(try archive.unlock(entries, password: ""), "\(index)")
            let confirmed = try XCTUnwrap(archive.unlock(entries, password: password), "\(index)")
            let staged = try await stage(archive, entries, password: confirmed)
            // 7-Zip은 항목을 이름순으로 다시 늘어놓는다.
            XCTAssertEqual(Set(staged), Set(contents), "\(index)")
            XCTAssertEqual(staged.count, contents.count, "\(index)")

            do {
                _ = try await stage(archive, entries, password: nil)
                XCTFail("비밀번호 없이 풀리면 안 됩니다: \(index)")
            } catch {
                guard case .passwordRequired = error as? ArchiveError else {
                    return XCTFail("\(index): \(error)")
                }
            }
        }
    }

    /// 확인 바이트만 보면 이 중 여럿이 통과하지만, 내용까지 맞는 것은 없다.
    func testWrongZipCryptoPasswordsNeverPassByChance() throws {
        let (archive, entries) = try open(decode(Self.cryptoUTF8))
        for number in 0 ..< 1_500 {
            XCTAssertNil(try archive.unlock(entries, password: "틀림\(number)"))
        }
    }

    func testTamperedAESEntryLeavesNoStagedFiles() async throws {
        var data = try decode(Self.aes192)
        let (archive, entries) = try open(data)
        let password = try XCTUnwrap(archive.unlock(entries, password: "abc123"))

        // 마지막 항목은 저장 방식이고 AE-2라 CRC가 없다. HMAC만이 바뀐 내용을 알아챈다.
        let local = try XCTUnwrap(data.range(of: Data([0x50, 0x4B, 0x03, 0x04]), options: .backwards))
        let nameLength = Int(data[local.lowerBound + 26])
        let extraLength = Int(data[local.lowerBound + 28])
        data[local.lowerBound + 30 + nameLength + extraLength + 12 + 2] ^= 1
        let (tampered, tamperedEntries) = try open(data)
        XCTAssertNil(try tampered.unlock(tamperedEntries, password: "abc123"))
        do {
            _ = try await stage(tampered, tamperedEntries, password: password)
            XCTFail("바뀐 내용을 풀면 안 됩니다.")
        } catch {
            guard case .corrupt = error as? ArchiveError else {
                return XCTFail("corrupt가 아님: \(error)")
            }
        }
        XCTAssertEqual(stagedNames(), [])
    }

    /// 암호화 헤더보다 작게 적은 크기로도 멈추지 않고 오류가 난다.
    func testTruncatedEncryptionHeaderIsRejected() throws {
        for base64 in [Self.cryptoUTF8, Self.aes256] {
            var data = try decode(base64)
            var start = data.startIndex
            while let header = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]), in: start ..< data.endIndex) {
                data.replaceSubrange(header.lowerBound + 20 ..< header.lowerBound + 24, with: [5, 0, 0, 0])
                start = header.upperBound
            }
            let (archive, entries) = try open(data)
            XCTAssertNil(try archive.unlock(entries, password: "abc123"))
        }
    }

    /// 여러 조각에 걸친 항목도 AES 카운터와 HMAC이 이어진다.
    func testLargeStoredAESEntry() async throws {
        let contents = Data((0 ..< 1_200_001).map { UInt8(truncatingIfNeeded: ($0 &* 31) ^ ($0 >> 9)) })
        let (archive, entries) = try open(Self.storedAES256(contents, password: "비밀"))
        let password = try XCTUnwrap(archive.unlock(entries, password: "비밀"))
        let staged = try await stage(archive, entries, password: password)
        XCTAssertEqual(staged, [contents])
    }

    /// 한 번에 암호화한 AE-2 항목 하나짜리 ZIP.
    private static func storedAES256(_ contents: Data, password: String) -> Data {
        let salt = [UInt8](1 ... 16)
        let key = HMACSHA1.pbkdf2(password: Array(password.utf8), salt: salt, rounds: 1_000, byteCount: 66)
        var stream: [UInt8] = []
        for counter in 1 ... (contents.count + 15) / 16 {
            stream += little(counter, 16)
        }
        AESBlockEncryptor(key: Array(key[..<32])).encrypt(&stream)
        let encrypted = zip(contents, stream).map { $0 ^ $1 }
        var mac = HMACSHA1(key: Array(key[32 ..< 64]))
        mac.update(encrypted)
        let body: [UInt8] = [salt, Array(key[64...]), encrypted, Array(mac.finalize()[..<10])].flatMap(\.self)

        let extra: [UInt8] = [0x01, 0x99, 7, 0, 2, 0, 0x41, 0x45, 3, 0, 0]
        let fields: [UInt8] = [
            little(51, 2), little(1, 2), little(99, 2), little(0, 8), little(body.count, 4),
            little(contents.count, 4), little(1, 2), little(extra.count, 2),
        ].flatMap(\.self)
        let local: [UInt8] = [little(0x0403_4B50, 4), fields, [0x61], extra, body].flatMap(\.self)
        let central: [UInt8] = [
            little(0x0201_4B50, 4), little(51, 2), fields, little(0, 14), [0x61], extra,
        ].flatMap(\.self)
        let end: [UInt8] = [
            little(0x0605_4B50, 4), little(0, 4), little(1, 2), little(1, 2),
            little(central.count, 4), little(local.count, 4), little(0, 2),
        ].flatMap(\.self)
        return Data(local + central + end)
    }

    private static func little(_ value: Int, _ count: Int) -> [UInt8] {
        (0 ..< count).map { $0 < 8 ? UInt8(truncatingIfNeeded: value >> (8 * $0)) : 0 }
    }

    // `한글/메모.txt`, `빈파일.txt`, `줄.txt`를 담은 고정 입력.

    /// Info-ZIP, ZipCrypto, UTF-8 비밀번호.
    private static let cryptoUTF8 = """
    UEsDBAoACQAAABUQmV3qizs9IQAAABUAAAARAAAA7ZWc6riAL+uplOuqqC50eHRfvatKv+rGX24uT5Ee/npowN13YBxayp5iS1s5/DjE2F5QSwcI
    6os7PSEAAAAVAAAAUEsDBAoACQAAABUQmV0AAAAADAAAAAAAAAANAAAA67mI7YyM7J28LnR4dHlJwVry8tasEwJi2FBLBwgAAAAADAAAAAAAAABQ
    SwMEFAAJAAgAFRCZXW91hZTPAAAAowgAAAcAAADspIQudHh0YMoSEROUY0T47FpsfhduAKqSFyW2TTmbU+21V01JB96JdgHkY8NlNpEeJdP4NH4s
    Vjva26KCdob54YUT+v1wxpsAC8vg6pa+XtdcPeylKDT/AxCed2221NdfLgFURv1WCYqAFBiBhW9f9fxcGevnzghbafZfHJQMZ+rn0waLwjvYxAzy
    HaE6iIa/IpEk3QZnDxVbOXLQN1lY36LGKNjhH8jjxnhuyR/RfuqgQaYti5k9xjxIhzvVC5BI0nPjb/rWyJR7GJW9AcbrABQAftV1UEsHCG91hZTP
    AAAAowgAAFBLAQIeAwoACQAAABUQmV3qizs9IQAAABUAAAARAAAAAAAAAAEAAAD/gQAAAADtlZzquIAv66mU66qoLnR4dFBLAQIeAwoACQAAABUQ
    mV0AAAAADAAAAAAAAAANAAAAAAAAAAAAAAD/gWAAAADruYjtjIzsnbwudHh0UEsBAh4DFAAJAAgAFRCZXW91hZTPAAAAowgAAAcAAAAAAAAAAQAA
    AP+BpwAAAOykhC50eHRQSwUGAAAAAAMAAwCvAAAAqwEAAAAA
    """

    /// Info-ZIP, ZipCrypto, CP949 비밀번호.
    private static let cryptoCP949 = """
    UEsDBAoACQAAABUQmV3qizs9IQAAABUAAAARAAAA7ZWc6riAL+uplOuqqC50eHRfwMQtMQj/symLOzPGzRCKR56Vko0dTmou3fEmuY/NGLtQSwcI
    6os7PSEAAAAVAAAAUEsDBAoACQAAABUQmV0AAAAADAAAAAAAAAANAAAA67mI7YyM7J28LnR4dFDy8onil8o+FuMbflBLBwgAAAAADAAAAAAAAABQ
    SwMEFAAJAAgAFRCZXW91hZTPAAAAowgAAAcAAADspIQudHh0CmQZL/C18VAYzmP2FNw3EoL31ELY2e/VwnUspASmk87fPVYMHx2C1TKp4HjmDUDx
    xVsCn4NB6J8jF3bZkX6bXkRYJybH3BedZCO9g9SSgd97mQ91Mc7XG0yttMUa9tqAq2eW2nJPbBKkkvmoFXZqH8U1ckk5T8/dpUIUbWpcA87fiN4r
    BXZPattESf3OEaRhn7R4iPOzJBGZw1Ak/c2DFEmTqC7HjdeMzF6GB83RYHChLd4VuitjKoqs8RW7EYGAUqptPAIrk2B0ViwnqYaeUEsHCG91hZTP
    AAAAowgAAFBLAQIeAwoACQAAABUQmV3qizs9IQAAABUAAAARAAAAAAAAAAEAAAD/gQAAAADtlZzquIAv66mU66qoLnR4dFBLAQIeAwoACQAAABUQ
    mV0AAAAADAAAAAAAAAANAAAAAAAAAAAAAAD/gWAAAADruYjtjIzsnbwudHh0UEsBAh4DFAAJAAgAFRCZXW91hZTPAAAAowgAAAcAAAAAAAAAAQAA
    AP+BpwAAAOykhC50eHRQSwUGAAAAAAMAAwCvAAAAqwEAAAAA
    """

    /// 7-Zip, AES-128(AE-2).
    private static let aes128 = """
    UEsDBDMAAQBjAAAAIQAAAAAAFAAAAAAAAAAKACEAuvPGxMDPLnR4dHVwEgABFUaIiOu5iO2MjOydvC50eHQBmQcAAgBBRQEAAG96t2v84ONdaPT4
    UFHZVOCAj5HEUEsDBDMAAQBjAAAAIQAAAAAA0QAAAKMIAAAGABsAwdkudHh0dXAMAAHALwhM7KSELnR4dAGZBwACAEFFAQgAeJvKyYHubQemO1Nm
    1bij+sDUpGQyPBkNuxIme55wDgVhC8tLXvthYHPScORMSvZENPsNGm+7ZLatRl++VOliZz2IzqnTAY5HEvNOG/N5XBd+t0PzSjfB1Bz3Nxy1LjBq
    +63nIQO46f0L0ZtOjKP9tUW5D75/6Mo/Oc5KkfPn1L0la6l8PiuepvtR3hlq5Z/oQ5JivLXhh+sHlXh8tQBa4fpGAzI2nhloZ20DM2ay847S/EAU
    l2eUbBJLpuCq3K0PR7IqG+DWqfZOeA8lxp2dB+pQSwMEMwABAGMAAAAhAAAAAAApAAAAFQAAAA0AJQDH0bHbL7jeuPAudHh0dXAWAAF/P5wv7ZWc
    6riAL+uplOuqqC50eHQBmQcAAgBBRQEAAG/WpGeHRatQcHvOVJF7AcsDtYjyYg7lflJuxg2R6Iqsp5D1AfZYlrHNUEsBAj8AMwABAGMAAAAhAAAA
    AAAUAAAAAAAAAAoAIQAAAAAAAAAgAAAAAAAAALrzxsTAzy50eHR1cBIAARVGiIjruYjtjIzsnbwudHh0AZkHAAIAQUUBAABQSwECPwAzAAEAYwAA
    ACEAAAAAANEAAACjCAAABgAbAAAAAAAAACAAAABdAAAAwdkudHh0dXAMAAHALwhM7KSELnR4dAGZBwACAEFFAQgAUEsBAj8AMwABAGMAAAAhAAAA
    AAApAAAAFQAAAA0AJQAAAAAAAAAgAAAAbQEAAMfRsdsvuN648C50eHR1cBYAAX8/nC/tlZzquIAv66mU66qoLnR4dAGZBwACAEFFAQAAUEsFBgAA
    AAADAAMACAEAAOYBAAAAAA==
    """

    /// 7-Zip, AES-192(AE-2), 저장 방식, `줄.txt` 없음.
    private static let aes192 = """
    UEsDBDMAAQBjAAAAIQAAAAAAGAAAAAAAAAAKACEAuvPGxMDPLnR4dHVwEgABFUaIiOu5iO2MjOydvC50eHQBmQcAAgBBRQIAAMpy80d3fPTq/uU3
    8abrmRRJzTZdkZ8FzFBLAwQzAAEAYwAAACEAAAAAAC0AAAAVAAAADQAlAMfRsdsvuN648C50eHR1cBYAAX8/nC/tlZzquIAv66mU66qoLnR4dAGZ
    BwACAEFFAgAAXq2uXVgiTwsiY7nAsYOXExISQkeDlsW2sDn7HvlkeCFZV0p2pjY54tMSeqFQUEsBAj8AMwABAGMAAAAhAAAAAAAYAAAAAAAAAAoA
    IQAAAAAAAAAgAAAAAAAAALrzxsTAzy50eHR1cBIAARVGiIjruYjtjIzsnbwudHh0AZkHAAIAQUUCAABQSwECPwAzAAEAYwAAACEAAAAAAC0AAAAV
    AAAADQAlAAAAAAAAACAAAABhAAAAx9Gx2y+43rjwLnR4dHVwFgABfz+cL+2VnOq4gC/rqZTrqqgudHh0AZkHAAIAQUUCAABQSwUGAAAAAAIAAgC5
    AAAA3gAAAAAA
    """

    /// 7-Zip, AES-256(AE-2).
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

    /// Python과 OpenSSL로 만든 AES-256(AE-1), 이름은 CP949, 비밀번호는 UTF-8.
    private static let aes256Version1 = """
    UEsDBDMAAQBjAAAAIVzqizs9NgAAABUAAAANAAsAx9Gx2y+43rjwLnR4dAGZBwABAEFFAwgAAAECAwQFBgcICQoLDA0OD0TktCM1ti3RhFHj5PB8
    fCSQweCki3fZHLmKfArKnAgldfjXAVVTUEsDBDMAAQBjAAAAIVwAAAAAHgAAAAAAAAAKAAsAuvPGxMDPLnR4dAGZBwABAEFFAwgAAQIDBAUGBwgJ
    CgsMDQ4PEB9i3WuFG/ETMT6DNEUaUEsDBDMAAQBjAAAAIVxvdYWU3wAAAKMIAAAGAAsAwdkudHh0AZkHAAEAQUUDCAACAwQFBgcICQoLDA0ODxAR
    u2VgsIb8X0RqNgvgNpWgUTPZz4S0vImFMUQjRe4RmP2Kr5DcaOdrVhUF5k7cn/x5f4NhM2lbMdaocEftQln7ODsWYFeRlwWGfU3AOcvkKvnsHYVS
    EuVknIXgLM/48XQ2wGYHIHJgemObNPbpgCzXDFhHUVeMyAE9F4IPzcJvjybyBbtahZJwGOw5bfckBQm5dPP17Zwi5FyZmnpfQuAkMRvIqhUaEhYo
    7/6EjbMuVTgpga+Y1Vfu3SI4lsA0XzgACCxWciRZziiC9r6wyVo7UEsBAjMAMwABAGMAAAAhXOqLOz02AAAAFQAAAA0ACwAAAAAAAAAAAAAAAAAA
    AMfRsdsvuN648C50eHQBmQcAAQBBRQMIAFBLAQIzADMAAQBjAAAAIVwAAAAAHgAAAAAAAAAKAAsAAAAAAAAAAAAAAGwAAAC688bEwM8udHh0AZkH
    AAEAQUUDCABQSwECMwAzAAEAYwAAACFcb3WFlN8AAACjCAAABgALAAAAAAAAAAAAAAC9AAAAwdkudHh0AZkHAAEAQUUDCABQSwUGAAAAAAMAAwDI
    AAAAywEAAAAA
    """
}
