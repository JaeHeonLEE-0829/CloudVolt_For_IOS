// swiftlint:disable type_body_length
import Foundation
import Observation
import SwiftUI
import VaultAppleAdapters
import VaultCore
import VaultUI

/// 앱 루트 표시 상태입니다. 알림 델리게이트 콜백(@Sendable)에서도
/// 연결 설정 시트를 열 수 있도록 뷰 값 캡처 대신 객체로 둡니다.
@MainActor
@Observable
final class RootPresentationState {
    var showsSafety = false
}

/// Setup 화면 액션을 실제 OAuth/Keychain 어댑터에 연결합니다.
///
/// Client ID는 사용자가 Setup 화면에서 입력한 값을 사용합니다.
/// 토큰과 Client ID는 Keychain에만 저장하고, 로그나 파일에 남기지 않습니다.
@MainActor
final class SetupIntegration {
    private let services: AppServiceIntegration
    private var authorizer: GoogleOAuthAuthorizer?
    private var isLoginInFlight = false

    init(services: AppServiceIntegration) {
        self.services = services
    }

    func login(clientID: String) async throws {
        // 짧은 간격으로 로그인이 두 번 기록된 사례(이슈 #28)를 막기
        // 위해 진행 중인 로그인이 있으면 중복 실행하지 않습니다.
        guard !isLoginInFlight else {
            AppActivityLog.log(category: .auth, message: "Google 로그인 요청 건너뜀 (이미 진행 중)")
            return
        }
        isLoginInFlight = true
        defer { isLoginInFlight = false }
        try await AppActivityLog.logged(category: .auth, action: "Google 로그인") {
            try await self.authorizeAndSave(clientID: clientID)
        }
    }

    private func authorizeAndSave(clientID: String) async throws {
        let configuration = GoogleOAuthConfiguration(clientID: clientID)
        let authorizer = GoogleOAuthAuthorizer(configuration: configuration)
        self.authorizer = authorizer
        let tokenSet = try await authorizer.authorize()
        let tokenStore = KeychainOAuthTokenStore(configuration: configuration)
        try await tokenStore.save(tokenSet)
        try await KeychainSecretStore().setSecret(
            clientID,
            forKey: KeychainKey.googleOAuthClientID
        )
    }

    func cancelLogin() {
        authorizer?.cancelAuthorization()
    }

    func makeActions() -> SetupActions {
        var actions = SetupActions(
            login: { clientID in
                try await self.login(clientID: clientID)
            },
            cancelLogin: {
                Task { @MainActor in
                    self.cancelLogin()
                }
            },
            saveVaultPasswords: { password, password2 in
                // File Provider 팩토리가 읽는 공유 Keychain 키
                // (vault.password/vault.password2)에 저장합니다.
                try await AppActivityLog.logged(category: .setup, action: "보관함 비밀번호 저장") {
                    try await self.services.saveVaultPasswords(
                        password: password,
                        password2: password2
                    )
                }
            }
        )
        let importKit = actions.importRecoveryKit
        actions.importRecoveryKit = { text in
            try await AppActivityLog.logged(category: .setup, action: "복구키트 읽기") {
                try await importKit(text)
            }
        }
        let saveKit = actions.saveRecoveryKit
        actions.saveRecoveryKit = { text in
            try await AppActivityLog.logged(category: .setup, action: "복구키트 저장") {
                try await saveKit(text)
            }
        }
        return actions
    }
}

/// 앱 루트입니다. Setup 흐름을 유지하면서 Privacy Blur, 앱 잠금 게이트,
/// 연결 설정 시트(구독 알림용), Share 큐 인계 확인을 얹습니다.
struct CloudVaultRootView: View {
    @State private var services: AppServiceIntegration
    @State private var setupIntegration: SetupIntegration
    @State private var extensionIntegration: AppExtensionIntegration
    @State private var safetyIntegration: AppSafetyIntegration
    @State private var safetyViewModel: SafetyViewModel
    @State private var browserViewModel: BrowserViewModel
    @State private var searchViewModel: SearchViewModel
    @State private var trashViewModel: TrashViewModel
    @State private var transferViewModel: TransferViewModel
    @State private var mediaViewModel: MediaViewModel
    @State private var transferKeeper: TransferBackgroundKeeper
    @State private var presentation = RootPresentationState()

    @Environment(\.scenePhase) private var scenePhase

    init() {
        let services = AppServiceIntegration()
        let extensionIntegration = AppExtensionIntegration()
        let safetyIntegration = AppSafetyIntegration(
            services: services,
            extensionIntegration: extensionIntegration
        )
        _services = State(initialValue: services)
        _setupIntegration = State(
            initialValue: SetupIntegration(services: services)
        )
        _extensionIntegration = State(initialValue: extensionIntegration)
        _safetyIntegration = State(initialValue: safetyIntegration)
        _safetyViewModel = State(
            initialValue: SafetyViewModel(
                actions: safetyIntegration.makeSafetyActions(),
                settings: safetyIntegration.settings
            )
        )
        // 탐색기·검색·휴지통·전송 모두 실제 보관함에 연결합니다.
        // 자격 증명은 호출 시점에 Keychain에서 읽으므로 초기 설정
        // 전에는 빈 목록으로 보이고, 설정 완료 후 실제 목록이
        // 불러와집니다. 샘플(목) 데이터는 표시하지 않습니다.
        var browserActions = services.makeBrowserActions()
        browserActions.authenticate = { reason in
            do {
                return try await safetyIntegration.confirmIdentity(reason: reason)
            } catch BiometricLockError.cancelled {
                throw CancellationError()
            }
        }
        let browserViewModel = BrowserViewModel(
            items: [],
            actions: browserActions,
            persistsPreferences: true
        )
        safetyIntegration.browserViewModel = browserViewModel
        _browserViewModel = State(initialValue: browserViewModel)
        _searchViewModel = State(initialValue: services.makeSearchViewModel())
        _trashViewModel = State(initialValue: services.makeTrashViewModel())
        let transferViewModel = services.makeTransferViewModel()
        let transferKeeper = TransferBackgroundKeeper()
        transferViewModel.onRefresh = { transferKeeper.apply($0) }
        _transferViewModel = State(initialValue: transferViewModel)
        _transferKeeper = State(initialValue: transferKeeper)
        // 파일을 눌렀을 때 뜨는 인앱 뷰어도 실제 보관함에서 내용을 읽습니다.
        _mediaViewModel = State(
            initialValue: MediaViewModel(actions: services.makeMediaActions(), defaults: .standard)
        )
    }

    private var showsSafetyBinding: Binding<Bool> {
        Binding(
            get: { presentation.showsSafety },
            set: { presentation.showsSafety = $0 }
        )
    }

    var body: some View {
        ZStack {
            mainContent
            if safetyIntegration.isLocked, extensionIntegration.isAuthenticated {
                lockGate
            }
            if scenePhase != .active {
                privacyCover
            }
        }
        .preferredColorScheme(preferredColorScheme)
        .dynamicTypeSize(dynamicTypeSize)
        .sheet(isPresented: showsSafetyBinding) {
            NavigationStack {
                SafetyView(viewModel: safetyViewModel, page: .connection)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("완료") { presentation.showsSafety = false }
                        }
                    }
            }
        }
        // 로그아웃 확인 창이 끝나지 않은 전송 수를 알려 줍니다.
        .environment(transferViewModel)
        .task {
            // 알림 델리게이트는 앱 시작 시 한 번 설치합니다. 본문 탭은
            // 연결 설정 화면을 엽니다.
            let presentation = presentation
            let extensionIntegration = extensionIntegration
            services.installNotificationDelegate {
                if extensionIntegration.isAuthenticated {
                    presentation.showsSafety = true
                }
            }
            if let notice = browserViewModel.recoveryNotice {
                AppRecovery.shared.report(notice)
            }
            await extensionIntegration.restoreOnLaunch()
            await fallBackToSetupIfCredentialsMissing()
            safetyIntegration.createSnapshotIfNeeded()
            await safetyIntegration.checkShareQueueHandoff()
            AppActivityLog.log(
                category: .app,
                message: "첫 화면 준비됨, 인증 상태 "
                    + (extensionIntegration.isAuthenticated ? "연결됨" : "미연결")
                    + ", 공유 업로드 대기 \(safetyIntegration.pendingShareCount)개"
            )
            if extensionIntegration.isAuthenticated {
                services.syncIndexInBackground()
                await services.refreshSubscriptionAlerts()
            }
        }
        .onChange(of: extensionIntegration.isAuthenticated) { _, isAuthenticated in
            if !isAuthenticated {
                // 로그아웃하면 연결 설정 시트를 닫고 초기 설정으로
                // 돌아갑니다(mainContent가 인증 상태를 봅니다).
                // 이전 계정의 탐색기 목록도 비웁니다.
                presentation.showsSafety = false
                browserViewModel.clearItems()
            }
        }
        .alert("저절로 고친 것이 있어요", isPresented: recoveryNoticePresented) {
            Button("확인") { AppRecovery.shared.dismissNotice() }
        } message: {
            Text(AppRecovery.shared.notice ?? "")
        }
        .onChange(of: NetworkStatus.shared.isOnline) { _, isOnline in
            if isOnline, extensionIntegration.isAuthenticated {
                services.syncIndexInBackground()
                Task { await safetyIntegration.checkShareQueueHandoff() }
            }
        }
        .onChange(of: browserViewModel.publishableFolderPaths) { _, folderPaths in
            // 탐색기 실목록이 바뀌면 Share 폴더 피커 스냅샷을 갱신합니다.
            if extensionIntegration.isAuthenticated, !folderPaths.isEmpty {
                extensionIntegration.publishFolderSnapshot(folderPaths)
            }
        }
        .onChange(of: browserViewModel.hiddenItems, initial: true) { _, items in
            extensionIntegration.publishHiddenItems(PublishedHiddenItems(
                ids: Set(items.keys),
                folderPaths: items.values.filter(\.isDirectory).map(\.path)
            ))
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background, .inactive:
                // 본인 확인 창이 떠도 비활성이 되므로, 그때는 앱을 떠난 것으로 치지 않습니다.
                if newPhase == .background || !safetyIntegration.isAuthenticating {
                    safetyIntegration.noteBackgrounded()
                }
                FilesAppSignal.send()
                if newPhase == .background {
                    transferKeeper.didEnterBackground()
                }
            case .active:
                safetyIntegration.noteForegrounded()
                transferKeeper.didBecomeActive()
                safetyIntegration.createSnapshotIfNeeded()
                Task {
                    extensionIntegration.syncExtensionSecrets()
                    await safetyIntegration.checkShareQueueHandoff()
                    if extensionIntegration.isAuthenticated {
                        services.syncIndexInBackground()
                        await services.refreshSubscriptionAlerts()
                    }
                    if safetyIntegration.isLocked, extensionIntegration.isAuthenticated {
                        await safetyIntegration.authenticate()
                    }
                }
            @unknown default:
                break
            }
        }
    }

    private var recoveryNoticePresented: Binding<Bool> {
        Binding(
            get: { AppRecovery.shared.notice != nil },
            set: { if !$0 { AppRecovery.shared.dismissNotice() } }
        )
    }

    /// 쉬던 작업을 다시 시작합니다.
    private func leaveSafeMode() {
        AppRecovery.shared.leaveSafeMode()
        services.syncIndexInBackground()
        Task {
            await transferViewModel.resumeAll()
            await browserViewModel.refreshItems()
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        if extensionIntegration.isAuthenticated {
            VaultBrowserRootView(
                viewModel: browserViewModel,
                searchViewModel: searchViewModel,
                trashViewModel: trashViewModel,
                transferViewModel: transferViewModel,
                mediaViewModel: mediaViewModel,
                safetyViewModel: safetyViewModel,
                playbackCacheActions: services.makePlaybackCacheActions()
            )
            .environment(\.fallbackVideoPlayer, .vlc)
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if AppRecovery.shared.isSafeMode {
                        SafeModeBanner(onLeave: leaveSafeMode)
                    }
                    pendingShareBanner
                }
            }
        } else {
            SetupView(
                viewModel: SetupViewModel(actions: setupIntegration.makeActions()),
                onCompleted: {
                    // 보관함 비밀번호가 공유 Keychain에 저장된 뒤에만
                    // 호출됩니다. 인증 상태를 게시하고 파일 앱에
                    // CloudVault 도메인을 등록한 뒤, 알림 권한 요청과
                    // 구독 상태·폴더 스냅샷 갱신을 이어서 수행합니다.
                    Task {
                        await extensionIntegration.handleSetupCompleted()
                        await safetyIntegration.checkShareQueueHandoff()
                        await services.requestNotificationAuthorization()
                        services.syncIndexInBackground()
                        await services.refreshSubscriptionAlerts()
                        // 목록이 바뀌면 아래 onChange가 폴더 스냅샷도 게시합니다.
                        await browserViewModel.refreshItems()
                    }
                }
            )
        }
    }

    /// 인증 상태는 "연결됨"인데 Keychain에 연결 정보가 없으면 초기
    /// 설정으로 돌아갑니다(다른 도구로 다시 서명해 덮어 설치한 경우 등).
    /// 빈 보관함과 "연결되지 않았어요" 경고만 보이는 상태를 막습니다.
    /// Keychain 조회 오류는 일시적일 수 있어 상태를 유지하고 로그만
    /// 남깁니다. Drive와 Keychain 값은 건드리지 않습니다.
    private func fallBackToSetupIfCredentialsMissing() async {
        guard extensionIntegration.isAuthenticated else { return }
        switch await services.storedCredentialState() {
        case .present:
            break
        case .missing:
            AppActivityLog.log(
                category: .auth,
                level: .warning,
                message: "인증 상태는 연결됨이지만 저장된 연결 정보가 없어 초기 설정으로 돌아감"
            )
            await extensionIntegration.handleLogout()
            services.invalidateCaches()
        case let .unreadable(status):
            let statusText = status.map { String($0) } ?? "알 수 없음"
            AppActivityLog.log(
                category: .auth,
                level: .error,
                message: "저장된 연결 정보 조회 실패 (Keychain 상태 \(statusText))"
            )
        }
    }

    @ViewBuilder
    private var pendingShareBanner: some View {
        if safetyIntegration.pendingShareCount > 0 {
            HStack(spacing: 10) {
                Label(
                    safetyIntegration.isUploadingShares
                        ? "공유로 받은 파일 \(safetyIntegration.pendingShareCount)개를 올릴 준비를 하고 있어요."
                        : "공유로 받은 파일 \(safetyIntegration.pendingShareCount)개를 아직 올리지 못했어요.",
                    systemImage: "square.and.arrow.up.on.square"
                )
                .font(.subheadline)
                if !safetyIntegration.isUploadingShares {
                    Button("다시 시도") {
                        Task { await safetyIntegration.checkShareQueueHandoff() }
                    }
                    .font(.subheadline.bold())
                    Button("닫기") {
                        safetyIntegration.dismissPendingShareNotice()
                    }
                    .font(.subheadline)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.top, 8)
            .padding(.horizontal, 16)
            .accessibilityElement(children: .combine)
        }
    }

    /// 앱 잠금 화면입니다.
    private var lockGate: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 52))
                .accessibilityHidden(true)
            Text("CloudVault가 잠겨 있어요")
                .font(.title2.bold())
            Text("\(safetyIntegration.biometryTitle)(으)로 본인 확인을 해 주세요.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let lockErrorMessage = safetyIntegration.lockErrorMessage {
                Text(lockErrorMessage)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { await safetyIntegration.authenticate() }
            } label: {
                if safetyIntegration.isAuthenticating {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("확인하고 있어요.")
                    }
                } else {
                    Label(
                        "\(safetyIntegration.biometryTitle)(으)로 잠금 풀기",
                        systemImage: "faceid"
                    )
                }
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(CloudVaultDesignTokens.onAccent)
            .disabled(safetyIntegration.isAuthenticating)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .task {
            await safetyIntegration.authenticate()
        }
    }

    /// 백그라운드·앱 스위처에서 내용을 가리는 Privacy Blur 오버레이입니다.
    private var privacyCover: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 48))
                    .accessibilityHidden(true)
                Text("CloudVault")
                    .font(.title3.bold())
            }
        }
        .accessibilityHidden(true)
    }

    private var preferredColorScheme: ColorScheme? {
        switch safetyIntegration.settings.theme {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private var dynamicTypeSize: DynamicTypeSize {
        switch safetyIntegration.settings.fontSize {
        case .small: .small
        case .normal: .large
        case .large: .xxLarge
        }
    }
}

@main
struct CloudVaultApp: App {
    init() {
        AppDiagnosticEvents.start()
    }

    var body: some Scene {
        WindowGroup {
            CloudVaultRootView()
        }
    }
}

// swiftlint:enable type_body_length
