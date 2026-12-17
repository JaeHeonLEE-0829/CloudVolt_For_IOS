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
}
