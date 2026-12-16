import SwiftUI
import VaultCore

/// 보기 메뉴입니다. 파일 앱처럼 보기 방식, 정렬, 분류를 따로 고릅니다(이슈 #19).
extension BrowserContentView {
    var viewOptionsMenu: some View {
        let preferences = viewModel.preferences
        return Menu {
            Picker("보기 방식", selection: $viewModel.preferences.viewMode) {
                ForEach(BrowserViewMode.allCases, id: \.self) { mode in
                    Label(mode.koreanTitle, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.inline)
            Section {
                sortMenu
                Menu {
                    Picker("분류", selection: $viewModel.preferences.groupingField) {
                        ForEach(BrowserGroupingField.allCases, id: \.self) { field in
                            Text(field.koreanTitle).tag(field)
                        }
                    }
                } label: {
                    Label("분류", systemImage: "rectangle.3.group")
                    Text(preferences.groupingField.koreanTitle)
                }
            }
            Section {
                Toggle("폴더 미리보기", isOn: $viewModel.preferences.folderPreviewsEnabled)
                // 포인터를 올려 보는 미리보기는 iPad에서만 씁니다.
                if horizontalSizeClass == .regular {
                    Picker("호버 미리보기 크기", selection: $viewModel.hoverPreviewSize) {
                        ForEach([200.0, 400, 600, 800, 1_000], id: \.self) { size in
                            Text("\(Int(size))px").tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        } label: {
            Label("보기 옵션", systemImage: preferences.viewMode.systemImage)
        }
    }

    private var sortMenu: some View {
        let preferences = viewModel.preferences
        return Menu {
            Picker("정렬 기준", selection: $viewModel.preferences.sortField) {
                ForEach(BrowserSortField.allCases, id: \.self) { field in
                    Text(field.koreanTitle).tag(field)
                }
            }
            Picker("방향", selection: $viewModel.preferences.sortDirection) {
                ForEach(BrowserSortDirection.allCases, id: \.self) { direction in
                    Text(direction.koreanTitle).tag(direction)
                }
            }
        } label: {
            Label("정렬", systemImage: "arrow.up.arrow.down")
            Text("\(preferences.sortField.koreanTitle) · \(preferences.sortDirection.koreanTitle)")
        }
        .pickerStyle(.inline)
    }
}

private extension BrowserViewMode {
    var systemImage: String {
        switch self {
        case .list: "list.bullet"
        case .iconsMedium: "square.grid.3x3"
        case .iconsLarge: "square.grid.2x2"
        case .iconsExtraLarge: "square"
        }
    }
}
