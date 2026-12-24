import SwiftUI
import VaultCore

/// 설정 화면입니다. 데스크톱 앱처럼 설정과 연결 설정으로 나눕니다(이슈 #17).
///
/// 기본 생성자는 목 데이터로 동작하고, 실연동은 코디네이터가 액션을 채운
/// 뷰 모델을 주입합니다.
public struct SafetyView: View {
    public enum Page {
        /// 이 기기에서 앱이 동작하는 방식입니다.
        case settings
        /// Google 계정과 저장 용량, 전체 백업입니다.
        case connection
    }

    @Bindable var viewModel: SafetyViewModel
    let page: Page
    var playbackCacheActions: PlaybackCacheSettingsActions?
    /// 동영상 화질 정책 설정 화면이 보여 줄 파일별 기억·폴더별 정책입니다.
    var mediaViewModel: MediaViewModel?
    /// 삭제를 되돌릴 수 있는 시간 설정을 바꿀 탐색기 뷰 모델입니다.
    var browserViewModel: BrowserViewModel?
    @State private var showsLogoutConfirmation = false
    /// 로그아웃을 누른 순간 끝나지 않은 전송 수입니다.
    @State private var unfinishedTransferCount = 0
    @Environment(TransferViewModel.self) private var transferViewModel: TransferViewModel?
    /// 되돌릴지 확인을 기다리는 백업입니다.
    @State var restoreTarget: SafetySnapshot?
    @Environment(\.colorScheme) var colorScheme

    public init(
        viewModel: SafetyViewModel = SafetyViewModel(),
        page: Page,
        playbackCacheActions: PlaybackCacheSettingsActions? = nil,
        mediaViewModel: MediaViewModel? = nil,
        browserViewModel: BrowserViewModel? = nil
    ) {
        self.viewModel = viewModel
        self.page = page
        self.playbackCacheActions = playbackCacheActions
        self.mediaViewModel = mediaViewModel
        self.browserViewModel = browserViewModel
    }

    public var body: some View {
        VaultList {
            if let statusMessage = viewModel.statusMessage {
                Section {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
                        .accessibilityLabel(statusMessage)
                }
            }
            switch page {
            case .settings:
                lockSection
                appearanceSection
                playbackCacheSection
                if let browserViewModel {
                    Section("압축") {
                        ArchivePasswordsLink(browserViewModel: browserViewModel)
                    }
                }
                updateSection
                snapshotSection
                diagnosticSection
                licenseSection
            case .connection:
                subscriptionSection
                decryptedBackupSection
                accountSection
            }
        }
        .navigationTitle(page == .settings ? "설정" : "연결 설정")
        .tint(CloudVaultDesignTokens.primaryAccent)
        .task {
            await viewModel.load()
        }
        .refreshable {
            await viewModel.load()
        }
        .task(id: viewModel.statusMessage) {
            guard viewModel.statusMessage != nil else { return }
            try? await Task.sleep(for: .seconds(viewModel.settings.noteAutoHideSeconds))
            if !Task.isCancelled {
                viewModel.dismissStatus()
            }
        }
        .alert(
            "로그아웃할까요?",
            isPresented: $showsLogoutConfirmation
        ) {
            Button("로그아웃", role: .destructive) {
                Task { await viewModel.logout() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text(logoutMessage)
        }
        .alert(
            "이 백업으로 되돌릴까요?",
            isPresented: restorePresented,
            presenting: restoreTarget
        ) { snapshot in
            Button("되돌리기", role: .destructive) {
                Task { await viewModel.restoreSnapshot(snapshot) }
            }
            Button("취소", role: .cancel) {}
        } message: { snapshot in
            Text(restoreMessage(for: snapshot))
        }
        .alert("문제가 생겼어요", isPresented: errorPresented) {
            Button("확인") { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var logoutMessage: String {
        let message = "이 기기에서 로그인 토큰과 보관함 비밀번호, 저장한 압축 비밀번호, 설정 백업을 지워요. Google Drive의 보관함 파일은 그대로 남고, 복구키트와 Client ID로 다시 연결할 수 있어요."
        guard unfinishedTransferCount > 0 else {
            return message
        }
        return "아직 끝나지 않은 전송 \(unfinishedTransferCount)개를 멈추고 목록에서 지워요. 받다 만 파일도 지우고, 다 받은 파일은 남겨요.\n\n"
            + message
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )
    }

    private var playbackCacheSection: some View {
        Section("재생") {
            NavigationLink {
                PlaybackCacheSettingsView(actions: playbackCacheActions)
            } label: {
                Label("재생 캐시", systemImage: "play.rectangle.on.rectangle")
            }
            if let mediaViewModel {
                NavigationLink {
                    PlaybackQualityPolicySettingsView(viewModel: mediaViewModel)
                } label: {
                    Label("동영상 화질 정책", systemImage: "tv")
                }
            }
        }
    }

    // MARK: - 계정

    @ViewBuilder
    private var accountSection: some View {
        if viewModel.canLogout {
            Section {
                Button(role: .destructive) {
                    unfinishedTransferCount = transferViewModel?.remainingItemCount ?? 0
                    showsLogoutConfirmation = true
                } label: {
                    if viewModel.isLoggingOut {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("로그아웃하고 있어요.")
                        }
                    } else {
                        Label("로그아웃", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
                .disabled(viewModel.isLoggingOut)
                .accessibilityLabel("로그아웃")
                .accessibilityHint("이 기기에서 로그인 토큰과 보관함 비밀번호를 지워요.")
            } header: {
                Text("계정")
            } footer: {
                Text("로그아웃하면 파일 앱의 CloudVault 위치도 함께 해제돼요.")
            }
        }
    }

    // MARK: - 진단 리포트

    private var diagnosticSection: some View {
        Section {
            if let report = viewModel.diagnosticReportText, !report.isEmpty {
                // 글자가 너무 많으면 화면이 느려져 앞부분만 보여주고, 공유는 전체를 합니다.
                Text(report.count > 20_000 ? "\(report.prefix(20_000))\n… 뒷부분은 공유한 파일에서 볼 수 있어요." : report)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityLabel("마스킹된 진단 리포트 미리보기")
                ShareLink(item: report) {
                    Label("진단 리포트 공유", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    Task { await viewModel.clearActivityLog() }
                } label: {
                    Label("활동 로그 지우기", systemImage: "trash")
                }
            }
            Button {
                Task { await viewModel.loadDiagnosticReport() }
            } label: {
                if viewModel.isLoadingDiagnosticReport {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("진단 리포트를 만들고 있어요.")
                    }
                } else {
                    Label(
                        viewModel.diagnosticReportText == nil
                            ? "진단 리포트 미리보기"
                            : "진단 리포트 다시 만들기",
                        systemImage: "stethoscope"
                    )
                }
            }
            .disabled(viewModel.isLoadingDiagnosticReport)
        } header: {
            Text("문제 해결 · 진단 리포트")
        } footer: {
            Text("앱이 한 일의 마스킹된 활동 로그가 함께 들어가요. 비밀번호·토큰·Drive ID·파일 이름은 자동으로 가려진 상태로만 공유돼요.")
        }
    }

    // MARK: - 앱 업데이트

    private var updateSection: some View {
        Section {
            Picker(selection: receivesTestReleasesBinding) {
                Text("정식만").tag(false)
                Text("시험판도").tag(true)
            } label: {
                Label("받을 버전", systemImage: "shippingbox")
            }
            if let updateStatusText = viewModel.updateStatusText {
                Label(updateStatusText, systemImage: "arrow.down.circle")
                    .accessibilityLabel(updateStatusText)
            }
            Button {
                Task { await viewModel.checkForUpdate() }
            } label: {
                if viewModel.isCheckingForUpdate {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("새 버전을 확인하고 있어요.")
                    }
                } else {
                    Label("새 버전 확인", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(viewModel.isCheckingForUpdate)
            NavigationLink {
                AppVersionListView(viewModel: viewModel)
            } label: {
                Label("버전 고르기", systemImage: "clock.arrow.circlepath")
            }
        } header: {
            Text("앱 업데이트")
        } footer: {
            Text(
                "새 버전은 하루 한 번까지만 확인해요. 시험판은 고친 내용이 올라올 때마다 나와서 먼저 써 볼 수 있지만, 문제가 있을 수 있어요. "
                    + "버전 고르기에서 원하는 버전을 설치하거나 옛 버전으로 되돌릴 수 있어요."
            )
        }
    }

    // MARK: - 앱 잠금
}
