@testable import VaultUI
import XCTest

/// 아이콘 보기의 칸 배치와 저장 공간 비율을 확인합니다.
final class VaultSurfaceTests: XCTestCase {
    func testGridFillsWidthWithoutOverflow() {
        for width in [320.0, 375, 430, 932, 1_366] {
            for minimum in [96.0, 128, 192] {
                let layout = BrowserGridLayout(width: width, minimumCellSize: minimum)
                let used = CGFloat(layout.columnCount) * (layout.cellSize + BrowserGridLayout.spacing)
                    - BrowserGridLayout.spacing + BrowserGridLayout.margin * 2
                XCTAssertEqual(used, width, accuracy: 0.01)
                XCTAssertGreaterThanOrEqual(layout.cellSize, minimum)
            }
        }
        XCTAssertEqual(BrowserGridLayout(width: 430, minimumCellSize: 96).columnCount, 3)
        // 아직 폭을 모를 때에도 칸 크기가 음수가 되지 않습니다.
        XCTAssertGreaterThan(BrowserGridLayout(width: 0, minimumCellSize: 96).cellSize, 0)
    }

    func testStorageFractionStaysInRange() {
        XCTAssertEqual(VaultStorageUsage(usedBytes: 1, totalBytes: 4).fraction, 0.25)
        XCTAssertEqual(VaultStorageUsage(usedBytes: 9, totalBytes: 4).fraction, 1)
        XCTAssertNil(VaultStorageUsage(usedBytes: 9, totalBytes: nil).fraction)
    }
}
