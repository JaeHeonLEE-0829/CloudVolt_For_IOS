import Foundation
import VaultCore
@testable import VaultUI
import XCTest

/// "불러오는 중" 표시가 기다리는 동안에만 뜨는지 확인합니다.
@MainActor
final class MediaViewModelLoadingTests: XCTestCase {
    private let items = ["영상.avi", "움짤.gif"].map {
        VaultBrowserItem(id: $0, name: $0, isDirectory: false, size: 1_000, path: "/" + $0)
    }

    func testBufferingEndsOnFailureAndWhenMovingOn() {
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)
        viewModel.setBuffering(true)
        XCTAssertTrue(viewModel.isWaitingForContent)
        viewModel.reportPlaybackFailure(errorDomain: "test", errorCode: 1)
        XCTAssertFalse(viewModel.isWaitingForContent)

        viewModel.setBuffering(true)
        viewModel.goTo(itemID: items[1].id)
        XCTAssertFalse(viewModel.isWaitingForContent)
        // 앞 영상의 늦은 알림은 사진 화면에 표시를 띄우지 않습니다.
        viewModel.setBuffering(true)
        XCTAssertFalse(viewModel.isWaitingForContent)
    }

    func testAnimationOriginalShowsWaitingUntilItArrives() async {
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
        var actions = MediaActions()
        actions.originalImageData = { _ in
            startedContinuation.yield()
            for await _ in gate {}
            return nil
        }
        let viewModel = MediaViewModel(actions: actions)
        let animation = items[1]
        viewModel.open(item: animation, in: items)
        let load = Task { await viewModel.originalImageData(for: animation) }
        for await _ in started {
            break
        }
        XCTAssertTrue(viewModel.isWaitingForContent)
        gateContinuation.finish()
        _ = await load.value
        XCTAssertFalse(viewModel.isWaitingForContent)
    }
}
