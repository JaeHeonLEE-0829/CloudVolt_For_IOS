import VaultMedia
import XCTest

final class VaultMediaTests: XCTestCase {
    func testThumbnailRenditions() {
        XCTAssertEqual(ThumbnailRendition.allCases.map(\.rawValue), [64, 256, 512, 1_024])
    }
}
