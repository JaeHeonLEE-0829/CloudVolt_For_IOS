import SwiftUI
import VaultCore

/// 시스템 플레이어가 열지 못하는 동영상(MKV 등)을 맡는 플레이어입니다.
///
/// `VaultUI`가 VLCKit에 의존하지 않도록 앱 타깃이 환경값으로 넣습니다.
public struct FallbackVideoPlayer: Sendable {
    let supports: @MainActor @Sendable (VaultBrowserItem) -> Bool
    let content: @MainActor @Sendable (MediaViewModel) -> AnyView

    public init(
        supports: @escaping @MainActor @Sendable (VaultBrowserItem) -> Bool,
        content: @escaping @MainActor @Sendable (MediaViewModel) -> AnyView
    ) {
        self.supports = supports
        self.content = content
    }
}

public extension EnvironmentValues {
    /// 앱이 넣지 않으면 모든 동영상을 시스템 플레이어로 엽니다.
    @Entry var fallbackVideoPlayer: FallbackVideoPlayer = .init(
        supports: { _ in false },
        content: { _ in AnyView(EmptyView()) }
    )
}
