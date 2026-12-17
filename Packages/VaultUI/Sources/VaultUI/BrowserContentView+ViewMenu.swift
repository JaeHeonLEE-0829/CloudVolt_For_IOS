import SwiftUI
import VaultCore

/// 보기 메뉴입니다. 파일 앱처럼 보기 방식, 정렬, 분류를 따로 고릅니다(이슈 #19).
struct BrowserViewOptionsMenu<Actions: View>: View {
    @Binding var preferences: BrowserDisplayPreferences
    /// 포인터를 올려 보는 미리보기 크기입니다. iPad에서만 넘깁니다.
    var hoverPreviewSize: Binding<Double>?
    /// 메뉴 맨 위에 두는 화면별 동작입니다.
    @ViewBuilder let actions: Actions

    var body: some View {
        Menu {
            Section { actions }
            Picker("보기 방식", selection: $preferences.viewMode) {
                ForEach(BrowserViewMode.allCases, id: \.self) { mode in
                    Label(mode.koreanTitle, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.inline)
            Section {
                sortMenu
                Menu {
                    Picker("분류", selection: $preferences.groupingField) {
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
                Toggle("폴더 미리보기", isOn: $preferences.folderPreviewsEnabled)
                if let hoverPreviewSize {
                    Picker("호버 미리보기 크기", selection: hoverPreviewSize) {
                        ForEach([200.0, 400, 600, 800, 1_000], id: \.self) { size in
                            Text("\(Int(size))px").tag(size)
                        }
                    }
                    .pickerStyle(.menu)
                }
            }
        } label: {
            Label("더 많은 동작과 보기", systemImage: "ellipsis")
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("정렬 기준", selection: $preferences.sortField) {
                ForEach(BrowserSortField.allCases, id: \.self) { field in
                    Text(field.koreanTitle).tag(field)
                }
            }
            Picker("방향", selection: $preferences.sortDirection) {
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
