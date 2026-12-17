import VaultCore
@testable import VaultUI
import XCTest

/// 뒤로 쓸기 판단과 썸네일 미리 받기를 확인합니다.
@MainActor
final class BrowserBackSwipeTests: XCTestCase {
    private typealias Coordinator = BackSwipeGesture.Coordinator

    func testOnlyClearRightwardSwipesGoBack() {
        let right = CGPoint(x: 300, y: 40)
        XCTAssertTrue(Coordinator.isBackSwipe(velocity: right, startX: 200, startsAtEdge: false))
        XCTAssertTrue(Coordinator.isBackSwipe(velocity: right, startX: 10, startsAtEdge: true))
        XCTAssertFalse(Coordinator.isBackSwipe(velocity: right, startX: 200, startsAtEdge: true))
        XCTAssertFalse(Coordinator.isBackSwipe(velocity: CGPoint(x: -300, y: 0), startX: 10, startsAtEdge: false))
        XCTAssertFalse(Coordinator.isBackSwipe(velocity: CGPoint(x: 100, y: 300), startX: 10, startsAtEdge: false))
    }

    func testPrefetchCoversOnlyUpcomingPhotosAndDropsFarOnes() {
        let viewModel = BrowserViewModel(items: [])
        let items = (0 ..< 60).map { index in
            VaultBrowserItem(
                id: "\(index)",
                name: index == 3 ? "3.mp4" : "\(index).jpg",
                isDirectory: false,
                path: "/\(index)"
            )
        }

        viewModel.prefetchThumbnails(after: items[0], in: items)
        XCTAssertEqual(Set(viewModel.thumbnailPrefetches.keys), Set((1 ... 12).map(String.init)).subtracting(["3"]))
        viewModel.prefetchThumbnails(after: items[40], in: items)
        XCTAssertEqual(Set(viewModel.thumbnailPrefetches.keys), Set((41 ... 52).map(String.init)))
        viewModel.cancelThumbnailPrefetches()
        XCTAssertTrue(viewModel.thumbnailPrefetches.isEmpty)
    }
}
