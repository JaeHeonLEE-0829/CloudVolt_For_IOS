import SwiftUI
import UIKit
import VaultCore
import VaultUI
import XCTest

/// 실제 화면을 띄워 폴더로 돌아온 위치와 화면 회전을 확인합니다.
@MainActor
final class BrowserScreenTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private static let folders = (0 ..< 300).map { index in
        let name = String(format: "폴더 %03d", index)
        return VaultBrowserItem(id: "folder-\(index)", name: name, isDirectory: true, path: "/\(name)")
    }

    private func makeViewModel(_ viewMode: BrowserViewMode) -> BrowserViewModel {
        var actions = BrowserActions.mock
        // 실제 앱처럼 폴더 그림이 화면보다 늦게 도착합니다.
        actions.folderPreviewItems = { path in
            try? await Task.sleep(for: .milliseconds(300))
            return (0 ..< 4).map { index in
                VaultBrowserItem(
                    id: "\(path)-\(index)",
                    name: "\(index).jpg",
                    isDirectory: false,
                    path: "\(path)/\(index).jpg"
                )
            }
        }
        return BrowserViewModel(
            items: Self.folders,
            preferences: BrowserDisplayPreferences(viewMode: viewMode),
            actions: actions
        )
    }

    private func show(_ viewModel: BrowserViewModel) async throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let host = UIHostingController(rootView: VaultBrowserRootView(viewModel: viewModel))
        host.traitOverrides.horizontalSizeClass = .compact
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        try await Task.sleep(for: .seconds(1))
        return host
    }

    /// 폴더에 들어갔다가 `leave`로 돌아온 뒤의 세로 스크롤 화면입니다.
    private func scrollViewAfterReturning(
        _ viewMode: BrowserViewMode,
        leave: (BrowserViewModel) -> Void
    ) async throws -> UIScrollView {
        let viewModel = makeViewModel(viewMode)
        let host = try await show(viewModel)
        viewModel.open(Self.folders[200])
        try await Task.sleep(for: .seconds(1))
        leave(viewModel)
        try await Task.sleep(for: .seconds(2))
        return try XCTUnwrap(
            descendants(of: host.view).compactMap { $0 as? UIScrollView }
                .first { $0.contentSize.height > $0.bounds.height * 2 }
        )
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    private func visibleMidY(_ scrollView: UIScrollView) -> CGFloat {
        scrollView.bounds.inset(by: scrollView.adjustedContentInset).midY
    }

    private func assertGridCentersFolder(_ leave: (BrowserViewModel) -> Void) async throws {
        let scrollView = try await scrollViewAfterReturning(.iconsMedium, leave: leave)
        // 화면 여백 16, 칸 너비 96, 칸 간격 16입니다. 이름 길이가 같아 줄 높이가 모두 같습니다.
        let columns = Int((scrollView.bounds.width - 16) / 112)
        let rows = (Self.folders.count + columns - 1) / columns
        let pitch = (scrollView.contentSize.height - 16) / CGFloat(rows)
        let folderMidY = 16 + CGFloat(200 / columns) * pitch + (pitch - 16) / 2
        XCTAssertEqual(visibleMidY(scrollView), folderMidY, accuracy: pitch / 2)
    }

    func testGridCentersFolderAfterGoingBack() async throws {
        try await assertGridCentersFolder { $0.goBack() }
    }

    func testGridCentersFolderAfterGoingHome() async throws {
        try await assertGridCentersFolder { $0.goHome() }
    }

    func testListCentersFolderAfterGoingBack() async throws {
        let scrollView = try await scrollViewAfterReturning(.list) { $0.goBack() }
        let rowHeight = scrollView.contentSize.height / CGFloat(Self.folders.count)
        XCTAssertEqual(visibleMidY(scrollView), rowHeight * 200.5, accuracy: rowHeight * 2)
    }

    /// 큰 iPhone은 가로로 돌리면 폭 분류가 바뀝니다. 화면을 갈아 끼우면 열어 둔 뷰어가 닫힙니다.
    func testTabsSurviveRotationOnLargePhone() async throws {
        let host = try await show(makeViewModel(.list))
        let tabs = try XCTUnwrap(tabBarController(in: host))
        host.traitOverrides.horizontalSizeClass = .regular
        try await Task.sleep(for: .seconds(1))
        XCTAssertIdentical(tabBarController(in: host), tabs)
    }

    private func tabBarController(in controller: UIViewController) -> UITabBarController? {
        for child in controller.children {
            if let found = child as? UITabBarController ?? tabBarController(in: child) {
                return found
            }
        }
        return nil
    }
}
