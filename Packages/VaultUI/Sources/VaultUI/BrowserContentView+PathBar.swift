import SwiftUI
import VaultCore

/// 폴더 이동입니다.
extension BrowserContentView {
    /// 누르면 뒤로 가고, 길게 누르면 위쪽 폴더를 고릅니다.
    var backMenu: some View {
        let title = viewModel.backDestinationTitle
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
            goBack()
        }
        .accessibilityLabel("뒤로, \(title)")
        .accessibilityHint("길게 누르면 위쪽 폴더를 고를 수 있어요")
    }

    /// 뒤로 가기 단추와 뒤로 쓸기가 함께 쓰는 한 번의 이동입니다.
    private func goBack() {
        switch viewModel.backAction {
        case .favorites:
            onReturnToFavorites()
        case .back:
            viewModel.goBack()
        case .up:
            viewModel.goUp()
        }
    }

    /// 키보드로 폴더를 옮기는 단축키입니다. 화면에는 보이지 않습니다.
    var navigationShortcuts: some View {
        Group {
            Button("뒤로") { goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(viewModel.backAction == .up)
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
                && viewModel.backAction != .up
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
                    goBack()
                    backSwipeOffset = 0
                }
            }
        )
    }
}
