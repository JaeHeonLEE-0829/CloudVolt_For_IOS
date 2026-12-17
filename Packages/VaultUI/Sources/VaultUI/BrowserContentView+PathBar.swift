import SwiftUI
import VaultCore

/// 폴더 이동입니다.
extension BrowserContentView {
    /// 누르면 뒤로 가고, 길게 누르면 위쪽 폴더를 고릅니다.
    var backMenu: some View {
        let title = VaultPath.lastComponent(of: backDestinationPath)
        return Menu {
            ForEach(viewModel.breadcrumbs.dropLast().reversed()) { segment in
                Button(segment.title, systemImage: segment.path == VaultPath.root ? "house" : "folder") {
                    viewModel.navigate(to: segment.path)
                }
            }
            if viewModel.history.canGoForward {
                Divider()
                Button("앞으로", systemImage: "chevron.right") { viewModel.goForward() }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .fontWeight(.semibold)
                // 이름이 길면 화면 제목과 단추가 밀립니다.
                if title.count <= 8 {
                    Text(title)
                }
            }
        } primaryAction: {
            goBackOrUp()
        }
        .accessibilityLabel("뒤로, \(title)")
        .accessibilityHint("길게 누르면 위쪽 폴더를 고를 수 있어요")
    }

    private var backDestinationPath: String {
        let history = viewModel.history
        return history.canGoBack
            ? history.entries[history.currentIndex - 1].path
            : VaultPath.parent(of: viewModel.currentPath)
    }

    private func goBackOrUp() {
        if viewModel.history.canGoBack {
            viewModel.goBack()
        } else {
            viewModel.goUp()
        }
    }

    /// 키보드로 폴더를 옮기는 단축키입니다. 화면에는 보이지 않습니다.
    var navigationShortcuts: some View {
        Group {
            Button("뒤로") { viewModel.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!viewModel.history.canGoBack)
            Button("앞으로") { viewModel.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!viewModel.history.canGoForward)
            Button("상위 폴더") { viewModel.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(!viewModel.history.canGoUp)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// 사이드바가 있는 넓은 화면과 선택 모드(끌어서 범위 선택)에서는 쓰지 않습니다.
    var backSwipeGesture: BackSwipeGesture {
        BackSwipeGesture(
            isEnabled: horizontalSizeClass == .compact
                && viewModel.history.canGoBack
                && !viewModel.selection.isSelectionMode,
            startsAtEdge: viewModel.preferences.viewMode == .list,
            onMove: { backSwipeOffset = $0 },
            onEnd: { goesBack, width in
                guard goesBack else {
                    withAnimation(.easeOut(duration: 0.2)) { backSwipeOffset = 0 }
                    return
                }
                withAnimation(.easeOut(duration: 0.15)) {
                    backSwipeOffset = width
                } completion: {
                    viewModel.goBack()
                    backSwipeOffset = 0
                }
            }
        )
    }
}
