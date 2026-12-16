// swiftlint:disable type_body_length
import Foundation
import Observation
import SwiftUI
import VaultAppleAdapters
import VaultCore
import VaultUI

/// 앱 루트 표시 상태입니다. 알림 델리게이트 콜백(@Sendable)에서도
/// 안전장치 시트를 열 수 있도록 뷰 값 캡처 대신 객체로 둡니다.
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
            return
        }
        isLoginInFlight = true
        defer { isLoginInFlight = false }
        let configuration = GoogleOAuthConfiguration(clientID: clientID)
        let authorizer = GoogleOAuthAuthorizer(configuration: configuration)
        self.authorizer = authorizer
        let tokenSet: OAuthTokenSet
        do {
            tokenSet = try await authorizer.authorize()
        } catch {
            AppActivityLog.logFailure(
                category: .auth,
                action: "Google 로그인",
                error: error
            )
            throw error
        }
        AppActivityLog.log(category: .auth, message: "Google 로그인 성공")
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
        SetupActions(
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
                AppActivityLog.log(
                    category: .setup,
                    message: "복구키트·보관함 비밀번호 저장 시도"
                )
                do {
                    try await self.services.saveVaultPasswords(
                        password: password,
                        password2: password2
                    )
                    AppActivityLog.log(
                        category: .setup,
                        message: "복구키트·보관함 비밀번호 저장 성공"
                    )
                } catch {
                    AppActivityLog.logFailure(
                        category: .setup,
                        action: "복구키트·보관함 비밀번호 저장",
                        error: error
                    )
                    throw error
                }
            }
        )
    }
}

/// 앱 루트입니다. Setup 흐름을 유지하면서 Privacy Blur, 앱 잠금 게이트,
/// 안전장치 시트, Share 큐 인계 확인을 얹습니다.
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
    /// 백그라운드에 들어갔다 돌아왔는지입니다(비정상 종료 기록용, 이슈 #28).
    @State private var wasBackgrounded = false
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
        _browserViewModel = State(
            initialValue: BrowserViewModel(
                items: [],
                actions: services.makeBrowserActions(),
                persistsPreferences: true
            )
        )
        _searchViewModel = State(initialValue: services.makeSearchViewModel())
        _trashViewModel = State(initialValue: services.makeTrashViewModel())
        _transferViewModel = State(initialValue: services.makeTransferViewModel())
        // 파일을 눌렀을 때 뜨는 인앱 뷰어도 실제 보관함에서 내용을 읽습니다.
        _mediaViewModel = State(
            initialValue: MediaViewModel(actions: services.makeMediaActions())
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
                SafetyView(viewModel: safetyViewModel)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("완료") { presentation.showsSafety = false }
                        }
                    }
            }
        }
        .task {
            // 알림 델리게이트는 앱 시작 시 한 번 설치합니다. 본문 탭은
            // 안전장치 화면을 엽니다.
            let presentation = presentation
            let extensionIntegration = extensionIntegration
            services.installNotificationDelegate {
                if extensionIntegration.isAuthenticated {
                    presentation.showsSafety = true
                }
            }
            await extensionIntegration.restoreOnLaunch()
            await fallBackToSetupIfCredentialsMissing()
            await safetyIntegration.checkShareQueueHandoff()
            // 이전 실행이 정상 종료(백그라운드 진입) 없이 끝났는지
            // 기록합니다(이슈 #28). 크래시·워치독·강제 종료를 다음
            // 실행에서 구분하기 위한 최소 장치입니다.
            let defaults = UserDefaults.standard
            let previousAbnormal = defaults.bool(forKey: "diagnostics.launchInProgress")
            defaults.set(true, forKey: "diagnostics.launchInProgress")
            if previousAbnormal {
                AppActivityLog.log(
                    category: .app,
                    level: .warning,
                    message: "이전 실행이 비정상 종료된 것으로 보입니다"
                )
            }
            AppActivityLog.log(
                category: .app,
                message: "앱 시작, 인증 상태 "
                    + (extensionIntegration.isAuthenticated ? "연결됨" : "미연결")
                    + ", 공유 업로드 대기 \(safetyIntegration.pendingShareCount)개"
            )
            if extensionIntegration.isAuthenticated {
                await services.refreshSubscriptionAlerts()
                await publishFolderSnapshotFromDrive()
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
        ) { _ in
            // 메모리 경고는 강제 종료 직전 신호라 사용량과 함께 남깁니다(이슈 #12, #21).
            let memoryText = AppDiagnosticsEnvironment.memoryFootprintMB().map { "\($0)MB" } ?? "알 수 없음"
            AppActivityLog.log(
                category: .app,
                level: .warning,
                message: "메모리 경고 받음, 앱 메모리 \(memoryText)"
            )
        }
        .onChange(of: extensionIntegration.isAuthenticated) { _, isAuthenticated in
            if !isAuthenticated {
                // 로그아웃하면 안전장치 시트를 닫고 초기 설정으로
                // 돌아갑니다(mainContent가 인증 상태를 봅니다).
                // 이전 계정의 탐색기 목록도 비웁니다.
                presentation.showsSafety = false
                browserViewModel.clearItems()
            }
        }
        .onChange(of: browserViewModel.publishableFolderPaths) { _, folderPaths in
            // 탐색기 실목록이 바뀌면 Share 폴더 피커 스냅샷을 갱신합니다.
            if extensionIntegration.isAuthenticated, !folderPaths.isEmpty {
                extensionIntegration.publishFolderSnapshot(folderPaths)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                // 정상적으로 백그라운드에 들어갔으므로 비정상 종료
                // 플래그를 내립니다. 이후 시스템이 앱을 정리해도
                // 비정상 종료로 기록되지 않습니다.
                UserDefaults.standard.set(
                    false,
                    forKey: "diagnostics.launchInProgress"
                )
                wasBackgrounded = true
                safetyIntegration.noteBackgrounded()
            case .inactive:
                safetyIntegration.noteBackgrounded()
            case .active:
                // 백그라운드에서 돌아온 경우에만 플래그를 다시 올려, 그 뒤의
                // 강제 종료도 잡습니다. 첫 실행 때는 위 시작 기록이 올립니다.
                if wasBackgrounded {
                    wasBackgrounded = false
                    UserDefaults.standard.set(true, forKey: "diagnostics.launchInProgress")
                }
                safetyIntegration.noteForegrounded()
                Task {
                    await safetyIntegration.checkShareQueueHandoff()
                    if extensionIntegration.isAuthenticated {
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

    @ViewBuilder
    private var mainContent: some View {
        if extensionIntegration.isAuthenticated {
            VaultBrowserRootView(
                viewModel: browserViewModel,
                searchViewModel: searchViewModel,
                trashViewModel: trashViewModel,
                transferViewModel: transferViewModel,
                mediaViewModel: mediaViewModel,
                playbackCacheActions: services.makePlaybackCacheActions()
            )
            .overlay(alignment: .bottomTrailing) {
                safetyButton
            }
            .overlay(alignment: .top) {
                pendingShareBanner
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
                        await services.refreshSubscriptionAlerts()
                        await browserViewModel.refreshItems()
                        await publishFolderSnapshotFromDrive()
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

    /// Drive 보관함 폴더 목록을 조회해 Share 폴더 피커 스냅샷으로
    /// 게시합니다. 실패하면 이전 스냅샷을 유지합니다.
    private func publishFolderSnapshotFromDrive() async {
        guard let folderPaths = try? await services.fetchVaultFolderPaths() else {
            return
        }
        extensionIntegration.publishFolderSnapshot(folderPaths)
    }

    /// 더보기 탭을 건드리지 않는 안전장치 진입 버튼입니다.
    private var safetyButton: some View {
        Button {
            presentation.showsSafety = true
        } label: {
            Label("안전장치", systemImage: "lock.shield.fill")
                .font(.subheadline.bold())
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .padding(.trailing, 16)
        .padding(.bottom, 84)
        .accessibilityLabel("안전장치 열기")
        .accessibilityHint("백업, 진단 리포트, 구독 알림, 앱 잠금 설정을 열어요.")
    }

    @ViewBuilder
    private var pendingShareBanner: some View {
        if safetyIntegration.pendingShareCount > 0 {
            HStack(spacing: 10) {
                Label(
                    "공유로 받은 항목 \(safetyIntegration.pendingShareCount)개가 업로드 대기 중이에요.",
                    systemImage: "square.and.arrow.up.on.square"
                )
                .font(.subheadline)
                Button("닫기") {
                    safetyIntegration.dismissPendingShareNotice()
                }
                .font(.subheadline.bold())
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
        // BGTaskScheduler 등록은 앱 실행 초기에 한 번만 합니다.
        // 실연동 지점: 코어 TransferEngine이 준비되면 핸들러 안에서
        // 엔진 재개(큐 복원·전송 계속)를 호출하세요. 전송 상태 변화는
        // AppExtensionIntegration.applyTransferSnapshot으로 넘기면
        // Live Activity 표시와 백그라운드 연장 예약이 함께 이뤄집니다.
        TransferBackgroundRegistration.register {
            // TODO(M5 실연동): 전송 엔진 계속 실행
        }
    }

    var body: some Scene {
        WindowGroup {
            CloudVaultRootView()
        }
    }
}

// swiftlint:enable type_body_length
