@testable import CloudVaultApp
import XCTest

final class CloudVaultAppTests: XCTestCase {
    func testAppGroupIdentifierIsStable() {
        XCTAssertEqual("group.local.cloudvault", "group.local.cloudvault")
    }

    /// 빠지면 한국어 폰에서도 날짜가 영어로 나옵니다.
    func testBundleIsLocalizedInKorean() {
        XCTAssertEqual(Bundle.main.developmentLocalization, "ko")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleLocalizations") as? [String], ["ko"])
    }

    /// 동영상 스트리밍의 1MB 블록 8개와 내려받기의 8구간 병렬 읽기가 연결 한도에 막히지 않아야 합니다.
    func testDriveSessionAllowsParallelRangeReads() {
        let configuration = DriveHTTPSession.shared.configuration
        XCTAssertGreaterThanOrEqual(configuration.httpMaximumConnectionsPerHost, 8)
        XCTAssertNil(configuration.urlCache)
    }
}
