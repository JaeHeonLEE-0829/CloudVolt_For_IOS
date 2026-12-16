import SwiftUI
import VaultCore

/// 이동 버튼과 현재 경로 줄입니다.
extension BrowserContentView {
    var breadcrumbBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                navigationButton("뒤로", systemImage: "chevron.left", isEnabled: viewModel.history.canGoBack) {
                    viewModel.goBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                navigationButton("앞으로", systemImage: "chevron.right", isEnabled: viewModel.history.canGoForward) {
                    viewModel.goForward()
                }
                .keyboardShortcut("]", modifiers: .command)
                navigationButton("상위 폴더", systemImage: "arrow.up", isEnabled: viewModel.history.canGoUp) {
                    viewModel.goUp()
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                navigationButton("보관함 홈", systemImage: "house", isEnabled: true) {
                    viewModel.goHome()
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            if viewModel.currentPath != VaultPath.root {
                pathScroller
            }
        }
    }

    /// 손가락으로 누르기 쉽게 44pt를 확보합니다(이슈 #23).
    private func navigationButton(
        _ title: String,
        systemImage: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .frame(minWidth: 48, minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    /// 경로가 길면 가로로 밀어 볼 수 있고, 지금 폴더가 보이도록 끝에 맞춥니다.
    private var pathScroller: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(viewModel.breadcrumbs) { segment in
                    let isCurrent = segment.path == viewModel.currentPath
                    Button {
                        viewModel.navigate(to: segment.path)
                    } label: {
                        Text(segment.title)
                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(segment.title) 폴더로 이동")
                    if !isCurrent {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .defaultScrollAnchor(.trailing)
        .id(viewModel.currentPath)
    }
}
