import SwiftUI
import VaultCore

/// 시스템 플레이어가 열지 못하는 동영상(MKV 등)을 맡는 플레이어입니다.
///
/// `VaultUI`가 VLCKit에 의존하지 않도록 앱 타깃이 환경값으로 넣습니다.
public struct FallbackVideoPlayer: Sendable {
    let supports: @MainActor @Sendable (VaultBrowserItem) -> Bool
    let content: @MainActor @Sendable (MediaViewModel) -> AnyView
    /// 앱이 대체 재생기를 연결했는지 여부입니다.
    /// 연결하지 않았으면 항목별 판별 결과가 있어도 시스템 플레이어로 엽니다.
    public let isAvailable: Bool

    public init(
        isAvailable: Bool = true,
        supports: @escaping @MainActor @Sendable (VaultBrowserItem) -> Bool,
        content: @escaping @MainActor @Sendable (MediaViewModel) -> AnyView
    ) {
        self.isAvailable = isAvailable
        self.supports = supports
        self.content = content
    }
}

@MainActor
public extension FallbackVideoPlayer {
    /// 이 동영상을 대체 재생기로 열어야 하는지 여부입니다.
    ///
    /// 확장자로 정해 둔 대상이거나, 시스템 플레이어가 영상 트랙을 그리지 못해
    /// 뷰 모델이 기록한 항목이거나, 옆에 자막 파일이 있는 동영상입니다.
    func handles(_ item: VaultBrowserItem, viewModel: MediaViewModel) -> Bool {
        supports(item) || (isAvailable
            && (viewModel.requiresFallbackPlayback(for: item) || !viewModel.externalSubtitles(for: item).isEmpty))
    }
}

public extension EnvironmentValues {
    /// 앱이 넣지 않으면 모든 동영상을 시스템 플레이어로 엽니다.
    @Entry var fallbackVideoPlayer: FallbackVideoPlayer = .init(
        isAvailable: false,
        supports: { _ in false },
        content: { _ in AnyView(EmptyView()) }
    )
}
