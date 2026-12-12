import VaultArchive
import XCTest

final class VaultArchiveTests: XCTestCase {
    func testArchivePathSafetyValidator() {
        let validator = ArchivePathSafetyValidator()
        XCTAssertTrue(validator.isSafeRelativePath("폴더/파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath("../파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath("/파일.txt"))
        XCTAssertFalse(validator.isSafeRelativePath(""))
    }
}
