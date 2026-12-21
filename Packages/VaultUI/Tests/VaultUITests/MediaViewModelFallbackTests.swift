import Foundation
import SwiftUI
import VaultCore
@testable import VaultUI
import XCTest

/// 시스템 플레이어가 영상을 그리지 못하는 동영상을 대체 재생기로 넘기는 흐름을 확인합니다.
@MainActor
final class MediaViewModelFallbackTests: XCTestCase {
    private func item(id: String, name: String) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: 1_000,
            path: "/\(name)"
        )
    }

    func testFallbackRecordedOnlyForVideoItem() {
        let items = [item(id: "video", name: "가.mp4"), item(id: "audio", name: "나.mp3")]
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)

        viewModel.useFallbackPlayback(for: "video")
        XCTAssertTrue(viewModel.requiresFallbackPlayback(for: items[0]))
        XCTAssertFalse(viewModel.requiresFallbackPlayback(for: items[1]))

        // 동영상이 아닌 항목이나 목록에 없는 항목은 기록하지 않습니다.
        viewModel.useFallbackPlayback(for: "audio")
        viewModel.useFallbackPlayback(for: "missing")
        XCTAssertFalse(viewModel.requiresFallbackPlayback(for: items[1]))
        XCTAssertEqual(viewModel.fallbackItemIDs, ["video"])
    }

    func testFallbackMemoryFollowsItemInGallery() {
        let items = [item(id: "a", name: "가.mp4"), item(id: "b", name: "나.mp4")]
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)
        viewModel.useFallbackPlayback(for: "a")

        viewModel.next()
        XCTAssertEqual(viewModel.currentItem?.id, "b")
        XCTAssertFalse(viewModel.requiresFallbackPlayback(for: items[1]))

        // 한 번 판별한 항목은 돌아와도 다시 판별하지 않고 대체 재생기로 엽니다.
        viewModel.previous()
        XCTAssertTrue(viewModel.requiresFallbackPlayback(for: items[0]))
    }

    func testFallbackPlayerHandlesDetectedItemOnlyWhenAvailable() {
        let items = [item(id: "a", name: "가.mp4")]
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)

        let available = FallbackVideoPlayer(
            isAvailable: true,
            supports: { _ in false },
            content: { _ in AnyView(EmptyView()) }
        )
        let unavailable = FallbackVideoPlayer(
            isAvailable: false,
            supports: { _ in false },
            content: { _ in AnyView(EmptyView()) }
        )
        let byExtension = FallbackVideoPlayer(
            isAvailable: false,
            supports: { _ in true },
            content: { _ in AnyView(EmptyView()) }
        )

        XCTAssertFalse(available.handles(items[0], viewModel: viewModel))
        // 확장자로 정해 둔 대상은 그대로 대체 재생기로 엽니다.
        XCTAssertTrue(byExtension.handles(items[0], viewModel: viewModel))

        viewModel.useFallbackPlayback(for: "a")
        XCTAssertTrue(available.handles(items[0], viewModel: viewModel))
        // 대체 재생기를 넣지 않은 화면(미리보기 등)에서는 판별 결과가 있어도 시스템 플레이어로 엽니다.
        XCTAssertFalse(unavailable.handles(items[0], viewModel: viewModel))
    }
}
