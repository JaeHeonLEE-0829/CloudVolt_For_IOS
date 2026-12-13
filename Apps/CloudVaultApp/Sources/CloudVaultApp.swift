import Foundation
import SwiftUI
import VaultAppleAdapters
import VaultCore
import VaultUI

/// Setup 화면 액션을 실제 OAuth/Keychain 어댑터에 연결합니다.
///
/// Client ID는 사용자가 Setup 화면에서 입력한 값을 사용합니다.
/// 토큰과 Client ID는 Keychain에만 저장하고, 로그나 파일에 남기지 않습니다.
@MainActor
final class SetupIntegration {
    private var authorizer: GoogleOAuthAuthorizer?

    func login(clientID: String) async throws {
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
        SetupActions(
            login: { clientID in
                try await self.login(clientID: clientID)
            },
            cancelLogin: {
                Task { @MainActor in
                    self.cancelLogin()
                }
            }
        )
    }
}

/// 안전장치 설정·앱 잠금·Share 큐 인계를 앱 루트에 연결합니다.
///
/// 설정 저장은 `UserDefaults`에, 잠금 판정은 코어
/// `AppLockStateMachine`에 맡깁니다. 백업 스냅샷과 진단 리포트는
/// 코어(`SafetyBackupStore(directory:)`, `DiagnosticReportBuilder`)에
/// 실제로 연결하고, 구독 상태와 복호화 계획은 Drive 실연동 전까지
/// 목 동작을 씁니다(`SubscriptionMonitor`·
/// `makeDecryptedBackupPlan(items:)` 연결 지점).
@MainActor
@Observable
final class AppSafetyIntegration {
    private(set) var settings: SafetySettings
    private(set) var lockErrorMessage: String?
    private(set) var isAuthenticating = false
    /// Share Extension이 적재해 둔 업로드 대기 항목 수입니다.
    private(set) var pendingShareCount = 0

    @ObservationIgnored
    private var lockMachine: AppLockStateMachine
    @ObservationIgnored
    private let biometricAdapter = BiometricLockAdapter()
    @ObservationIgnored
    private let defaults: UserDefaults

    private enum DefaultsKey {
        static let biometricLockEnabled = "safety.biometricLockEnabled"
        static let autoLockInterval = "safety.autoLockInterval"
        static let theme = "safety.theme"
        static let fontSize = "safety.fontSize"
        static let noteAutoHideSeconds = "safety.noteAutoHideSeconds"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = Self.loadSettings(from: defaults)
        settings = loaded
        // 잠금이 켜져 있으면 상태 머신이 시작 시점부터 잠긴 상태입니다.
        lockMachine = AppLockStateMachine(
            isEnabled: loaded.isBiometricLockEnabled,
            interval: loaded.autoLockInterval
        )
    }

    var isLocked: Bool {
        settings.isBiometricLockEnabled && lockMachine.isLocked
    }

    var biometryTitle: String {
        biometricAdapter.biometryKind.koreanTitle
    }

    /// 안전장치 화면 액션을 만듭니다.
    ///
    /// 백업·진단·설정 저장은 실제로 동작하고, 구독·복호화 계획은
    /// Drive 실연동 전까지 목 동작을 씁니다.
    func makeSafetyActions() -> SafetyActions {
        var actions = SafetyActions.mock
        actions.loadSnapshots = { [weak self] in
            try await self?.loadSnapshots() ?? []
        }
        actions.createSnapshot = { [weak self] in
            try await self?.createSnapshot() ?? []
        }
        actions.loadDiagnosticReport = { [weak self] in
            await self?.makeDiagnosticReport() ?? ""
        }
        actions.saveSettings = { [weak self] newSettings in
            await self?.applySettings(newSettings)
        }
        return actions
    }

    /// App Group 컨테이너 하위 안전 백업 저장소입니다.
    private func backupStore() -> SafetyBackupStore? {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: VaultCoreModule.appGroupIdentifier
        ) else {
            return nil
        }
        return SafetyBackupStore(
            directory: containerURL.appendingPathComponent(
                "SafetyBackups",
                isDirectory: true
            )
        )
    }

    private func loadSnapshots() throws -> [SafetySnapshot] {
        guard let store = backupStore() else { return [] }
        return try store.listSnapshots().map { metadata in
            SafetySnapshot(
                id: metadata.id,
                createdAt: metadata.createdAt,
                reason: metadata.reason,
                sizeBytes: metadata.totalBytes,
                fileCount: metadata.fileCount,
                isVerified: store.verify(snapshotID: metadata.id)
            )
        }
    }

    private func createSnapshot() throws -> [SafetySnapshot] {
        guard let store = backupStore() else {
            throw AppSafetyError.backupUnavailable
        }
        // 실연동 지점: 즐겨찾기·전송 큐 등 로컬 상태 파일을 함께 넣으세요.
        let settingsData = try JSONSerialization.data(
            withJSONObject: [
                "biometricLockEnabled": settings.isBiometricLockEnabled,
                "autoLockIntervalSeconds": settings.autoLockInterval.rawValue,
                "theme": settings.theme.rawValue,
                "fontSize": settings.fontSize.rawValue,
                "noteAutoHideSeconds": settings.noteAutoHideSeconds,
            ],
            options: [.sortedKeys]
        )
        _ = try store.createSnapshot(
            reason: .manual,
            files: [LocalStateFile(name: "settings.json", data: settingsData)],
            now: Date()
        )
        return try loadSnapshots()
    }

    private func makeDiagnosticReport() -> String {
        let appVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "알 수 없음"
        return DiagnosticReportBuilder().makeReport(
            appVersion: appVersion,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            indexState: "확인 전",
            transferSummary: "공유 업로드 대기 \(pendingShareCount)개"
        )
    }

    func applySettings(_ newSettings: SafetySettings) {
        settings = newSettings
        defaults.set(newSettings.isBiometricLockEnabled, forKey: DefaultsKey.biometricLockEnabled)
        defaults.set(newSettings.autoLockInterval.rawValue, forKey: DefaultsKey.autoLockInterval)
        defaults.set(newSettings.theme.rawValue, forKey: DefaultsKey.theme)
        defaults.set(newSettings.fontSize.rawValue, forKey: DefaultsKey.fontSize)
        defaults.set(newSettings.noteAutoHideSeconds, forKey: DefaultsKey.noteAutoHideSeconds)
        let wasLocked = lockMachine.isLocked
        lockMachine = AppLockStateMachine(
            isEnabled: newSettings.isBiometricLockEnabled,
            interval: newSettings.autoLockInterval
        )
        if wasLocked, newSettings.isBiometricLockEnabled {
            lockMachine.lockNow()
        }
    }

    /// 백그라운드 전환을 상태 머신에 알립니다(자동 잠금 타이머 시작).
    func noteBackgrounded() {
        lockMachine.appDidEnterBackground(now: Date())
    }

    /// 포그라운드 복귀를 알립니다. 자동 잠금 시간이 지났으면 잠깁니다.
    func noteForegrounded() {
        _ = lockMachine.appWillEnterForeground(now: Date())
    }

    /// 생체 인증으로 잠금을 풉니다.
    func authenticate() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let authenticated = try await biometricAdapter.authenticate(
                reason: "CloudVault 잠금을 풀기 위해 본인 확인이 필요해요."
            )
            guard authenticated else {
                lockErrorMessage = "본인 확인에 실패했어요. 다시 시도해 주세요."
                return
            }
            lockMachine.unlock()
            lockErrorMessage = nil
        } catch {
            lockErrorMessage = (error as? LocalizedError)?.errorDescription
                ?? "본인 확인에 실패했어요. 다시 시도해 주세요."
        }
    }

    /// Share 큐 인계 확인 경계입니다.
    ///
    /// 앱 실행·포그라운드 복귀 시 대기 항목 수를 확인합니다.
    /// 실연동 지점: 코어 전송 엔진이 준비되면 여기서 `pending()`을
    /// 꺼내 업로드 큐로 넘기고, 성공한 항목을 `markHandedOff(id:)`로
    /// 제거하세요. 지금은 개수만 표시합니다.
    func checkShareQueueHandoff() async {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: VaultCoreModule.appGroupIdentifier
        ) else {
            pendingShareCount = 0
            return
        }
        let queue = ShareUploadQueue(
            directory: containerURL.appendingPathComponent(
                "ShareUploadQueue",
                isDirectory: true
            )
        )
        let records = (try? queue.pending()) ?? []
        pendingShareCount = records.count
    }

    func dismissPendingShareNotice() {
        pendingShareCount = 0
    }

    // MARK: - 설정 저장 변환

    private static func loadSettings(from defaults: UserDefaults) -> SafetySettings {
        SafetySettings(
            isBiometricLockEnabled: defaults.bool(forKey: DefaultsKey.biometricLockEnabled),
            autoLockInterval: AutoLockInterval(
                rawValue: defaults.integer(forKey: DefaultsKey.autoLockInterval)
            ) ?? .immediate,
            theme: SafetyTheme(
                rawValue: defaults.string(forKey: DefaultsKey.theme) ?? ""
            ) ?? .system,
            fontSize: SafetyFontSize(
                rawValue: defaults.string(forKey: DefaultsKey.fontSize) ?? ""
            ) ?? .normal,
            noteAutoHideSeconds: defaults.object(forKey: DefaultsKey.noteAutoHideSeconds) as? Int ?? 10
        )
    }
}

/// 앱 안전장치 연결 오류입니다.
enum AppSafetyError: Error, LocalizedError {
    case backupUnavailable

    var errorDescription: String? {
        switch self {
        case .backupUnavailable:
            "백업 저장 공간을 열지 못했어요. 앱을 다시 실행해 주세요."
        }
    }
}

/// 앱 루트입니다. Setup 흐름을 유지하면서 Privacy Blur, 앱 잠금 게이트,
/// 안전장치 시트, Share 큐 인계 확인을 얹습니다.
struct CloudVaultRootView: View {
    @State private var setupIntegration = SetupIntegration()
    @State private var safetyIntegration: AppSafetyIntegration
    @State private var safetyViewModel: SafetyViewModel
    @State private var isSetupCompleted = false
    @State private var showsSafety = false

    @Environment(\.scenePhase) private var scenePhase

    init() {
        let integration = AppSafetyIntegration()
        _safetyIntegration = State(initialValue: integration)
        _safetyViewModel = State(
            initialValue: SafetyViewModel(
                actions: integration.makeSafetyActions(),
                settings: integration.settings
            )
        )
    }

    var body: some View {
        ZStack {
            mainContent
            if safetyIntegration.isLocked, isSetupCompleted {
                lockGate
            }
            if scenePhase != .active {
                privacyCover
            }
        }
        .preferredColorScheme(preferredColorScheme)
        .dynamicTypeSize(dynamicTypeSize)
        .sheet(isPresented: $showsSafety) {
            NavigationStack {
                SafetyView(viewModel: safetyViewModel)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("완료") { showsSafety = false }
                        }
                    }
            }
        }
        .task {
            await safetyIntegration.checkShareQueueHandoff()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background, .inactive:
                safetyIntegration.noteBackgrounded()
            case .active:
                safetyIntegration.noteForegrounded()
                Task {
                    await safetyIntegration.checkShareQueueHandoff()
                    if safetyIntegration.isLocked, isSetupCompleted {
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
        if isSetupCompleted {
            // 실제 Drive 목록 연동 전까지는 목 데이터 탐색기를 보여줍니다.
            VaultBrowserRootView()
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
                    isSetupCompleted = true
                    // 인증이 끝나면 파일 앱에 CloudVault 도메인을 등록합니다.
                    Task {
                        try? await FileProviderDomainRegistrar().registerDomain()
                        await safetyIntegration.checkShareQueueHandoff()
                    }
                }
            )
        }
    }

    /// 더보기 탭을 건드리지 않는 안전장치 진입 버튼입니다.
    private var safetyButton: some View {
        Button {
            showsSafety = true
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
        // 엔진 재개(큐 복원·전송 계속)를 호출하고, 전송 시작 시
        // TransferBackgroundTaskAdapter().scheduleContinuation()으로
        // 백그라운드 연장을 예약하세요.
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
