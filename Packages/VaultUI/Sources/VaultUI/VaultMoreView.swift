import SwiftUI
import VaultCore

/// 더보기 탭에서 들어가는 화면입니다. 값으로 이동해야 아이패드 사이드바가 경로를 비워 걷어 낼 수 있습니다.
enum VaultMoreDestination: Hashable {
    case trash
    case hidden
    case settings
    case connection
    case integrity
}

/// 더보기 탭입니다. 휴지통과 설정, 도구를 둡니다.
struct VaultMoreView: View {
    @Bindable var trashViewModel: TrashViewModel
    let safetyViewModel: SafetyViewModel
    let browserViewModel: BrowserViewModel
    var playbackCacheActions: PlaybackCacheSettingsActions?
    /// 동영상 화질 정책 설정 화면에 넘길 미디어 뷰 모델입니다.
    var mediaViewModel: MediaViewModel?
    var onOpenMusic: () -> Void = {}
    /// 지금 설치된 앱의 버전·빌드·커밋입니다.
    var appBuildInfo = AppBuildInfo(infoDictionary: Bundle.main.infoDictionary)

    var body: some View {
        VaultList {
            Section {
                NavigationLink(value: VaultMoreDestination.trash) {
                    Label("휴지통", systemImage: "trash")
                }
                .accessibilityLabel("Google Drive 휴지통 열기")
                if mediaViewModel != nil {
                    NavigationLink(value: VaultMoreDestination.hidden) {
                        Label("숨김 파일 보기", systemImage: "eye.slash")
                    }
                }
            }
            Section {
                NavigationLink(value: VaultMoreDestination.settings) {
                    Label("설정", systemImage: "gearshape")
                }
                NavigationLink(value: VaultMoreDestination.connection) {
                    Label("연결 설정", systemImage: "link")
                }
            }
            Section {
                if browserViewModel.integrity != nil {
                    NavigationLink(value: VaultMoreDestination.integrity) {
                        Label("무결성 검사", systemImage: "checkmark.shield")
                    }
                }
            } header: {
                Text("도구")
            } footer: {
                Text("MEGA에서 가져오기는 PC 버전에서만 할 수 있어요.")
            }
            Section("앱 정보") {
                LabeledContent("버전", value: appBuildInfo.displayText)
                    .textSelection(.enabled)
                    .accessibilityLabel("앱 버전 \(appBuildInfo.displayText)")
            }
        }
        .navigationTitle("더보기")
        .navigationDestination(for: VaultMoreDestination.self) { destination in
            switch destination {
            case .trash:
                VaultTrashView(viewModel: trashViewModel)
            case .hidden:
                if let mediaViewModel {
                    HiddenItemsView(
                        viewModel: browserViewModel,
                        mediaViewModel: mediaViewModel,
                        onOpenMusic: onOpenMusic
                    )
                }
            case .settings:
                SafetyView(
                    viewModel: safetyViewModel,
                    page: .settings,
                    playbackCacheActions: playbackCacheActions,
                    mediaViewModel: mediaViewModel,
                    browserViewModel: browserViewModel
                )
            case .connection:
                SafetyView(viewModel: safetyViewModel, page: .connection)
            case .integrity:
                if let integrity = browserViewModel.integrity {
                    IntegrityVerifyView(viewModel: integrity, browserViewModel: browserViewModel)
                }
            }
        }
    }
}
