import SwiftUI
import UIKit
import VaultCore
import VaultUI
import XCTest

/// 동영상 화면이 열 때와 폰을 돌린 뒤에 화면 전체와 정확히 맞는지 확인합니다.
@MainActor
final class MediaViewerScreenTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        window?.isHidden = true
        window = nil
        try await Task.sleep(for: .seconds(1))
    }

    func testVideoFillsScreenAfterRotation() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let items = (1 ... 2).map {
            VaultBrowserItem(id: "video-\($0)", name: "\($0).mkv", isDirectory: false, path: "/\($0).mkv")
        }
        let viewModel = MediaViewModel()
        viewModel.open(item: items[0], in: items)
        let player = FallbackVideoPlayer(supports: { _ in true }, content: { _ in AnyView(PlayerProbe()) })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: NavigationStack { MediaViewerView(viewModel: viewModel) }
                .environment(\.fallbackVideoPlayer, player)
        )
        window.makeKeyAndVisible()
        self.window = window
        try await Task.sleep(for: .seconds(2))
        try assertPlayerFillsScreen(window)

        for orientation in [UIInterfaceOrientationMask.landscapeRight, .portrait] {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
            try await Task.sleep(for: .seconds(2))
            XCTAssertEqual(window.bounds.width > window.bounds.height, orientation == .landscapeRight)
            try assertPlayerFillsScreen(window)
        }
    }

    private func assertPlayerFillsScreen(_ window: UIWindow, line: UInt = #line) throws {
        let player = try XCTUnwrap(descendants(of: window).first { $0 is PlayerProbe.ProbeView }, line: line)
        let frame = player.convert(player.bounds, to: window)
        XCTAssertEqual(frame.minX, 0, accuracy: 1, line: line)
        XCTAssertEqual(frame.minY, 0, accuracy: 1, line: line)
        XCTAssertEqual(frame.width, window.bounds.width, accuracy: 1, line: line)
        XCTAssertEqual(frame.height, window.bounds.height, accuracy: 1, line: line)
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}

private struct PlayerProbe: UIViewRepresentable {
    final class ProbeView: UIView {}

    func makeUIView(context _: Context) -> ProbeView {
        ProbeView()
    }

    func updateUIView(_: ProbeView, context _: Context) {}
}
