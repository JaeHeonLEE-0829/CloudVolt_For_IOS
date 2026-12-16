import XCTest
@testable import VaultCore

final class AppBuildInfoTests: XCTestCase {
    func testDisplayTextIncludesBuildAndCommit() {
        let info = AppBuildInfo(infoDictionary: [
            "CFBundleShortVersionString": "0.2.5",
            "CFBundleVersion": "8",
            "CloudVaultGitCommit": "1a2b3c4",
        ])
        XCTAssertEqual(info.displayText, "0.2.5 (빌드 8, 커밋 1a2b3c4)")
    }

    func testMissingOrUnexpandedValuesAreHidden() {
        let info = AppBuildInfo(infoDictionary: [
            "CFBundleShortVersionString": "0.2.5",
            "CloudVaultGitCommit": "$(CLOUDVAULT_GIT_COMMIT)",
        ])
        XCTAssertEqual(info.displayText, "0.2.5 (빌드 알 수 없음)")
        XCTAssertNil(info.commit)
    }

    func testNilDictionary() {
        let info = AppBuildInfo(infoDictionary: nil)
        XCTAssertEqual(info.version, "알 수 없음")
    }
}
