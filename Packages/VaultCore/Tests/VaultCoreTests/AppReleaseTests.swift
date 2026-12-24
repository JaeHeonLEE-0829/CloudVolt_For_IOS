import Foundation
import VaultCore
import XCTest

/// 버전 고르기에 쓰는 GitHub 릴리스 해석과 SideStore 주소 테스트입니다.
final class AppReleaseTests: XCTestCase {
    private static let download = "https://github.com/JaeHeonLEE-0829/CloudVolt_For_IOS/releases/download"

    /// GitHub 응답의 릴리스 하나입니다. `address`가 없으면 올바른 주소를 넣습니다.
    private func release(
        _ tag: String,
        body: String? = nil,
        draft: Bool = false,
        prerelease: Bool? = nil,
        file: String = "CloudVault.ipa",
        address: String? = nil
    ) -> [String: Any] {
        [
            "tag_name": tag,
            "draft": draft,
            "prerelease": prerelease ?? tag.hasPrefix("test-"),
            "published_at": "2026-12-24T16:05:43Z",
            "body": body ?? NSNull(),
            "assets": [
                ["name": "sidestore-source.json", "size": 2_195, "browser_download_url": "\(Self.download)/\(tag)/a.json"],
                ["name": file, "size": 23_515_308, "browser_download_url": address ?? "\(Self.download)/\(tag)/\(file)"],
            ],
        ]
    }

    private func parse(_ releases: [[String: Any]], includesTest: Bool = true) throws -> [AppRelease] {
        let data = try JSONSerialization.data(withJSONObject: releases)
        return try XCTUnwrap(AppRelease.parseGitHubReleases(data, includesTestReleases: includesTest))
    }

    func testReadsFormalAndTestReleasesNewestFirst() throws {
        let releases = [
            release("v1.0.31", body: "CloudVault 1.0.31 (127), 서명 없는 설치 파일입니다.\r\n\r\n- 고침 (99)"),
            release("test-1.0.31-b130", body: "- 버전 고르기"),
            release("test-1.0.31-b128"),
            release("v1.0.32", body: "CloudVault 1.0.32 (131), 서명 없는 설치 파일입니다."),
        ]
        let all = try parse(releases)
        XCTAssertEqual(all.map(\.title), ["1.0.32", "1.0.31 시험판 (빌드 130)", "1.0.31 시험판 (빌드 128)", "1.0.31"])
        XCTAssertEqual(all.map(\.number.build), [131, 130, 128, 127])
        XCTAssertEqual(all[1].notes, "- 버전 고르기")
        XCTAssertEqual(all[2].notes, "")
        XCTAssertEqual(all.map(\.lastCommit), [nil, "버전 고르기", nil, nil])
        XCTAssertEqual(all[3].ipaBytes, 23_515_308)
        XCTAssertEqual(all[3].ipaURL.absoluteString, "\(Self.download)/v1.0.31/CloudVault.ipa")
        XCTAssertEqual(
            all[1].pageURL.absoluteString,
            "https://github.com/JaeHeonLEE-0829/CloudVolt_For_IOS/releases/tag/test-1.0.31-b130"
        )
        XCTAssertNotNil(all[3].publishedAt)
        XCTAssertEqual(try parse(releases, includesTest: false).map(\.tagName), ["v1.0.32", "v1.0.31"])
    }

    func testSkipsReleasesThatCannotBeInstalled() throws {
        let releases = [
            release("v1.0.40", draft: true),
            release("v1.0.40", prerelease: true),
            release("test-1.0.31-b130", prerelease: false),
            release("v1.0.40-beta"),
            release("test-1.0.40"),
            release("최신"),
            release("v1.0.40", file: "CloudVault.zip"),
            release("v1.0.40", address: "https://example.com/CloudVault.ipa"),
            release("v1.0.40", address: "\(Self.download)/../../../../other/app/releases/download/v1/CloudVault.ipa"),
            release("v1.0.25"),
            release("v1.0.26"),
        ]
        XCTAssertEqual(try parse(releases).map(\.tagName), ["v1.0.26"])
        XCTAssertNil(AppRelease.parseGitHubReleases(Data(#"{"message":"rate limit"}"#.utf8), includesTestReleases: true))
    }

    func testSideStoreURLKeepsDownloadAddressIntact() throws {
        for address in [
            "\(Self.download)/v1.0.31/CloudVault-1.0.31.ipa",
            "https://example.com/한글 파일.ipa?a=1&url=2%20+#끝",
        ] {
            let url = try XCTUnwrap(AppRelease.sideStoreInstallURL(downloadAddress: address))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.scheme, "sidestore")
            XCTAssertEqual(components.host, "install")
            XCTAssertNil(components.fragment)
            XCTAssertEqual(components.queryItems, [URLQueryItem(name: "url", value: address)])
        }
        XCTAssertEqual(
            AppRelease.sideStoreInstallURL(downloadAddress: "https://a.b/가?c&d%")?.absoluteString,
            "sidestore://install?url=https%3A%2F%2Fa.b%2F%EA%B0%80%3Fc%26d%25"
        )
    }

    func testDowngradeWarning() throws {
        let current = try XCTUnwrap(AppReleaseNumber(tag: "test-1.0.32-b140"))
        let warning = { (tag: String) in AppReleaseNumber(tag: tag)?.downgradeWarning(from: current) }
        XCTAssertNil(warning("test-1.0.32-b140"))
        XCTAssertNil(warning("v1.0.33"))
        XCTAssertEqual(warning("v1.0.31"), "옛 버전에는 그 뒤에 생긴 기능이 없어요.")
        XCTAssertEqual(warning("v1.0.30")?.contains("숨긴 폴더"), true)
    }

    func testCurrentBuildNumber() {
        let info = AppBuildInfo(version: "1.0.31", build: "130", commit: nil)
        XCTAssertEqual(info.releaseNumber, AppReleaseNumber(tag: "test-1.0.31-b130"))
        XCTAssertNil(AppBuildInfo(infoDictionary: nil).releaseNumber)
    }
}
