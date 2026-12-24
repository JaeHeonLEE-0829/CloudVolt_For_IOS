// swiftlint:disable opening_brace file_length
import Foundation
import Observation
import VaultCore

/// M8 안전장치 화면이 바깥 세상과 닿는 지점을 클로저로 주입받는 구조입니다.
///
/// 코어(`SafetyBackupStore`·`DiagnosticReportBuilder`·`SubscriptionMonitor`·
/// `makeDecryptedBackupPlan(items:)`) API가 병렬 구현 중이라, 이 파일은 UI
/// 표시 모델만으로 독립 동작합니다.
/// 코디네이터가 실제 코어를 연결할 때 아래 매핑으로 클로저를 채우면 됩니다.
///
/// - `loadSnapshots`/`createSnapshot`: App Group 컨테이너 하위 디렉터리로
///   `SafetyBackupStore(directory:)`를 만들어 스냅샷 메타데이터
///   (`BackupSnapshotMetadata`)를 `SafetySnapshot`으로 변환합니다.
/// - `loadDiagnosticReport`: `DiagnosticReportBuilder().makeReport(...)` 결과를
///   `maskedText`로 마스킹한 문자열만 돌려줍니다. 원본(토큰·Drive ID·암호명)은
///   UI에 절대 전달하지 마세요.
/// - `loadSubscriptionStatus`: `SubscriptionMonitor`가 판정한
///   `SubscriptionState`/`SubscriptionAlert`를 표시 모델로 변환합니다.
/// - `loadDecryptedBackupPlan`: `makeDecryptedBackupPlan(items:)`의
///   `DecryptedBackupPlan`을 항목 수·총 용량으로 요약해 돌려줍니다.
///
/// 기본값은 목 동작(`SafetyActions.mock`)이라 실제 계정 없이도 화면 흐름을
/// 확인할 수 있습니다.
public struct SafetyActions: Sendable {
    /// 백업 스냅샷 목록을 최신순으로 불러옵니다.
    public var loadSnapshots: @Sendable () async throws -> [SafetySnapshot]
    /// 수동 백업 스냅샷을 만들고 갱신된 목록을 돌려줍니다.
    public var createSnapshot: @Sendable () async throws -> [SafetySnapshot]
    /// 지금 상태를 먼저 백업한 뒤 스냅샷으로 되돌리고, 되돌린 설정을 돌려줍니다.
    public var restoreSnapshot: @Sendable (_ id: String) async throws -> SafetySettings
    /// 마스킹이 끝난 진단 리포트 텍스트를 불러옵니다.
    public var loadDiagnosticReport: @Sendable () async throws -> String
    /// 진단 리포트를 공유 경계(공유 시트 등)로 넘깁니다.
    public var shareDiagnosticReport: @Sendable (_ maskedText: String) async throws -> Void
    /// Google 저장 용량 구독 상태를 불러옵니다.
    public var loadSubscriptionStatus: @Sendable () async throws -> SafetySubscriptionStatus
    /// 전체 복호화 백업 계획을 불러옵니다.
    public var loadDecryptedBackupPlan: @Sendable () async throws -> SafetyDecryptedBackupPlan
    /// 전체 복호화 백업을 시작합니다(대상 선택은 어댑터 몫입니다).
    public var startDecryptedBackup: @Sendable () async throws -> Void
    /// 안전장치·화면 설정을 저장합니다.
    public var saveSettings: @Sendable (_ settings: SafetySettings) async throws -> Void
    /// 구독 알림을 내일 아침 9시로 미루고 재알림 시각을 돌려줍니다.
    ///
    /// 코디네이터는 `SubscriptionAlertCoordinator.snoozeTomorrow()`를
    /// 연결하세요. 미룰 알림이 없으면 `nil`을 돌려줍니다.
    public var snoozeSubscriptionAlert: @Sendable () async throws -> Date?
    /// 전체 복호화 백업을 진행률과 함께 실행합니다.
    ///
    /// 코디네이터는 `DecryptedVaultBackupService`나 북마크 러너를 연결하고,
    /// 코어 `DecryptedBackupProgress`를 표시 모델로 바꿔 전달하세요.
    /// `nil`이면 기존 `startDecryptedBackup`만 사용합니다.
    public var runDecryptedBackup: (
        @Sendable (
            _ conflictPolicy: TransferConflictPolicy,
            _ progress: @escaping @MainActor @Sendable (SafetyDecryptedBackupProgress) -> Void
        ) async throws -> SafetyDecryptedBackupResult
    )?
    /// 진행 중인 전체 복호화 백업을 취소합니다.
    public var cancelDecryptedBackup: @Sendable () async -> Void
    /// 로그아웃합니다. 토큰·보관함 비밀번호 삭제와 인증 상태·도메인
    /// 해제는 앱 계층이 수행합니다. `nil`이면 로그아웃 버튼을 숨깁니다.
    public var logout: (@Sendable () async throws -> Void)?
    /// 사용자가 입력한 Google One 종료일을 저장하고 갱신된 구독
    /// 상태를 돌려줍니다. `nil`이면 종료일을 지웁니다.
    ///
    /// Google One 종료일은 Drive API가 알려 주지 않아 사용자가 직접
    /// 입력합니다. 코디네이터는 기록에 저장한 뒤 구독 알림 평가를
    /// 다시 실행해 종료 7일 전·종료일 예약을 갱신하세요.
    public var saveSubscriptionExpiryDate: @Sendable (_ expiryDate: Date?) async throws
        -> SafetySubscriptionStatus
    /// 기기 안에 남는 활동 로그를 지웁니다(이슈 #7).
    public var clearActivityLog: @Sendable () async -> Void
    /// 최신 릴리즈와 비교한 새 버전 안내 문구를 돌려줍니다(이슈 #6).
    /// 실패해도 오류를 던지지 않고 안내 문구로 알립니다.
    public var loadUpdateStatus: @Sendable () async -> String
    /// 설치할 수 있는 버전을 새것부터 불러옵니다. 시험판은 설정에서 켰을 때만 넣습니다.
    public var loadReleases: @Sendable () async throws -> [AppRelease]
    /// 지금 상태를 백업한 뒤 SideStore에 설치를 맡깁니다. 백업하지 못하면 오류를 던집니다.
    /// SideStore를 열 수 없으면 릴리스 페이지를 열고 `false`를 돌려줍니다.
    public var installRelease: @Sendable (_ release: AppRelease) async throws -> Bool

    public init(
        loadSnapshots: @escaping @Sendable () async throws -> [SafetySnapshot] = { [] },
        createSnapshot: @escaping @Sendable () async throws -> [SafetySnapshot] = { [] },
        restoreSnapshot: @escaping @Sendable (String) async throws -> SafetySettings = { _ in SafetySettings() },
        loadDiagnosticReport: @escaping @Sendable () async throws -> String = { "" },
        shareDiagnosticReport: @escaping @Sendable (String) async throws -> Void = { _ in },
        loadSubscriptionStatus: @escaping @Sendable () async throws -> SafetySubscriptionStatus = {
            SafetySubscriptionStatus()
        },
        loadDecryptedBackupPlan: @escaping @Sendable () async throws -> SafetyDecryptedBackupPlan = {
            SafetyDecryptedBackupPlan()
        },
        startDecryptedBackup: @escaping @Sendable () async throws -> Void = {},
        saveSettings: @escaping @Sendable (SafetySettings) async throws -> Void = { _ in },
        snoozeSubscriptionAlert: @escaping @Sendable () async throws -> Date? = { nil },
        runDecryptedBackup: (
            @Sendable (
                TransferConflictPolicy,
                @escaping @MainActor @Sendable (SafetyDecryptedBackupProgress) -> Void
            ) async throws -> SafetyDecryptedBackupResult
        )? = nil,
        cancelDecryptedBackup: @escaping @Sendable () async -> Void = {},
        logout: (@Sendable () async throws -> Void)? = nil,
        saveSubscriptionExpiryDate: @escaping @Sendable (Date?) async throws
            -> SafetySubscriptionStatus = { expiryDate in
                SafetySubscriptionStatus(endsAt: expiryDate)
            },
        clearActivityLog: @escaping @Sendable () async -> Void = {},
        loadUpdateStatus: @escaping @Sendable () async -> String = {
            "새 버전을 확인하지 못했어요."
        },
        loadReleases: @escaping @Sendable () async throws -> [AppRelease] = { [] },
        installRelease: @escaping @Sendable (AppRelease) async throws -> Bool = { _ in true }
    ) {
        self.loadSnapshots = loadSnapshots
        self.createSnapshot = createSnapshot
        self.restoreSnapshot = restoreSnapshot
        self.loadDiagnosticReport = loadDiagnosticReport
        self.shareDiagnosticReport = shareDiagnosticReport
        self.loadSubscriptionStatus = loadSubscriptionStatus
        self.loadDecryptedBackupPlan = loadDecryptedBackupPlan
        self.startDecryptedBackup = startDecryptedBackup
        self.saveSettings = saveSettings
        self.snoozeSubscriptionAlert = snoozeSubscriptionAlert
        self.runDecryptedBackup = runDecryptedBackup
        self.cancelDecryptedBackup = cancelDecryptedBackup
        self.logout = logout
        self.saveSubscriptionExpiryDate = saveSubscriptionExpiryDate
        self.clearActivityLog = clearActivityLog
        self.loadUpdateStatus = loadUpdateStatus
        self.loadReleases = loadReleases
        self.installRelease = installRelease
    }

    /// 목 액션입니다. 실제 파일·계정에 닿지 않고 예시 데이터만 돌려줍니다.
    public static var mock: SafetyActions {
        SafetyActions(
            loadSnapshots: { SafetyMockData.snapshots },
            createSnapshot: {
                let created = SafetySnapshot(
                    id: "mock-snapshot-\(UUID().uuidString)",
                    createdAt: Date(),
                    reason: .manual,
                    sizeBytes: 1_048_576,
                    fileCount: 12,
                    isVerified: true
                )
                return [created] + SafetyMockData.snapshots
            },
            loadDiagnosticReport: { SafetyMockData.diagnosticReport },
            shareDiagnosticReport: { _ in },
            loadSubscriptionStatus: { SafetyMockData.subscriptionStatus },
            loadDecryptedBackupPlan: { SafetyMockData.decryptedBackupPlan },
            startDecryptedBackup: {},
            saveSettings: { _ in },
            snoozeSubscriptionAlert: {
                SubscriptionMonitor().nextMorning(from: Date())
            },
            runDecryptedBackup: { _, progress in
                let plan = SafetyMockData.decryptedBackupPlan
                for step in 1 ... 3 {
                    let fraction = Double(step) / 3
                    await progress(
                        SafetyDecryptedBackupProgress(
                            completedFileCount: Int(Double(plan.itemCount) * fraction),
                            totalFileCount: plan.itemCount,
                            completedBytes: Int64(Double(plan.totalBytes) * fraction),
                            totalBytes: plan.totalBytes,
                            currentRelativePath: step < 3 ? "사진/가족사진.jpg" : nil
                        )
                    )
                }
                return SafetyDecryptedBackupResult(
                    writtenFileCount: plan.itemCount,
                    skippedFileCount: 0,
                    writtenBytes: plan.totalBytes,
                    failureCount: 0,
                    wasCancelled: false
                )
            },
            cancelDecryptedBackup: {},
            saveSubscriptionExpiryDate: { expiryDate in
                let mock = SafetyMockData.subscriptionStatus
                let state = SubscriptionState(
                    expiryDate: expiryDate,
                    totalQuotaBytes: mock.totalBytes,
                    usedQuotaBytes: mock.usedBytes
                )
                return SafetySubscriptionStatus(
                    alert: SubscriptionMonitor().evaluate(state: state, now: Date()),
                    endsAt: expiryDate,
                    usedBytes: mock.usedBytes,
                    totalBytes: mock.totalBytes
                )
            }
        )
    }
}

/// Google 저장 용량 구독 상태의 표시 모델입니다(`SubscriptionState` 매핑 대상).
public struct SafetySubscriptionStatus: Equatable, Sendable {
    /// 활성 알림입니다. 없으면 `.none`입니다.
    public var alert: SubscriptionAlert
    /// 구독 종료일입니다. 알 수 없으면 `nil`입니다.
    public var endsAt: Date?
    public var usedBytes: Int64
    public var totalBytes: Int64
    /// "내일 다시 알림"으로 미뤄 둔 재알림 시각입니다.
    public var snoozedUntil: Date?

    public init(
        alert: SubscriptionAlert = .none,
        endsAt: Date? = nil,
        usedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        snoozedUntil: Date? = nil
    ) {
        self.alert = alert
        self.endsAt = endsAt
        self.usedBytes = max(usedBytes, 0)
        self.totalBytes = max(totalBytes, 0)
        self.snoozedUntil = snoozedUntil
    }

    /// 0...1 사용률입니다. 전체 용량을 모르면 0입니다.
    public var usageFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(totalBytes), 0), 1)
    }
}

/// 전체 복호화 백업 계획의 표시 모델입니다(`DecryptedBackupPlan` 매핑 대상).
public struct SafetyDecryptedBackupPlan: Equatable, Sendable {
    public var itemCount: Int
    public var totalBytes: Int64
    /// 백업 대상 설명입니다. 예: "파일 앱에서 고른 폴더".
    public var destinationDescription: String

    public init(
        itemCount: Int = 0,
        totalBytes: Int64 = 0,
        destinationDescription: String = "파일 앱에서 고른 폴더"
    ) {
        self.itemCount = max(itemCount, 0)
        self.totalBytes = max(totalBytes, 0)
        self.destinationDescription = destinationDescription
    }

    public var isEmpty: Bool {
        itemCount == 0
    }
}

/// 화면 테마 설정입니다.
public enum SafetyTheme: String, CaseIterable, Equatable, Hashable, Sendable {
    case system
    case light
    case dark

    public var koreanTitle: String {
        switch self {
        case .system: "시스템"
        case .light: "라이트"
        case .dark: "다크"
        }
    }
}

/// 글자 크기 설정입니다.
public enum SafetyFontSize: String, CaseIterable, Equatable, Hashable, Sendable {
    case small
    case normal
    case large

    public var koreanTitle: String {
        switch self {
        case .small: "작게"
        case .normal: "보통"
        case .large: "크게"
        }
    }
}

/// 안전장치·화면 설정 묶음입니다.
public struct SafetySettings: Equatable, Sendable {
    /// Face ID / Touch ID 앱 잠금 사용 여부입니다.
    public var isBiometricLockEnabled: Bool
    /// 백그라운드 전환 후 자동 잠금까지의 시간입니다.
    public var autoLockInterval: AutoLockInterval
    public var theme: SafetyTheme
    public var fontSize: SafetyFontSize
    /// 알림 자동 닫힘 시간(초)입니다. 5/10/20/30 중 하나를 씁니다.
    public var noteAutoHideSeconds: Int
    /// 커밋마다 나오는 시험판도 업데이트로 받을지 여부입니다.
    public var receivesTestReleases: Bool

    /// 알림 자동 닫힘으로 고를 수 있는 값(초)입니다.
    public static let noteAutoHideOptions = [5, 10, 20, 30]

    public init(
        isBiometricLockEnabled: Bool = false,
        autoLockInterval: AutoLockInterval = .immediate,
        theme: SafetyTheme = .system,
        fontSize: SafetyFontSize = .normal,
        noteAutoHideSeconds: Int = 10,
        receivesTestReleases: Bool = false
    ) {
        self.isBiometricLockEnabled = isBiometricLockEnabled
        self.autoLockInterval = autoLockInterval
        self.theme = theme
        self.fontSize = fontSize
        self.noteAutoHideSeconds = Self.noteAutoHideOptions.contains(noteAutoHideSeconds)
            ? noteAutoHideSeconds
            : 10
        self.receivesTestReleases = receivesTestReleases
    }
}

public extension BackupReason {
    /// 안전장치 화면에 보여줄 한국어 이름입니다.
    var safetyKoreanTitle: String {
        switch self {
        case .daily: "일일 백업"
        case .newBuild: "새 빌드 백업"
        case .beforeRestore: "복원 전 백업"
        case .manual: "수동 백업"
        }
    }
}

public extension AutoLockInterval {
    /// 안전장치 화면에 보여줄 한국어 이름입니다.
    var safetyKoreanTitle: String {
        switch self {
        case .immediate: "즉시"
        case .oneMinute: "1분 뒤"
        case .fiveMinutes: "5분 뒤"
        case .fifteenMinutes: "15분 뒤"
        }
    }

    /// 화면에서 고를 수 있는 자동 잠금 시간 목록입니다.
    static var safetyOptions: [AutoLockInterval] {
        AutoLockInterval.allCases
    }
}

public extension SubscriptionAlert {
    /// 구독 알림의 한국어 제목입니다. 코어 문구를 그대로 씁니다.
    var safetyKoreanTitle: String {
        koreanTitle
    }

    /// 구독 알림의 한국어 설명입니다. 코어 문구를 그대로 씁니다.
    var safetyKoreanMessage: String {
        koreanMessage
    }
}

/// 안전장치 화면 뷰 모델입니다.
@MainActor
@Observable
public final class SafetyViewModel {
    public private(set) var snapshots: [SafetySnapshot] = []
    public private(set) var diagnosticReportText: String?
    public private(set) var subscriptionStatus = SafetySubscriptionStatus()
    public private(set) var decryptedBackupPlan: SafetyDecryptedBackupPlan?
    public private(set) var settings: SafetySettings
    public private(set) var isLoading = false
    public private(set) var isCreatingSnapshot = false
    public private(set) var isRestoringSnapshot = false
    public private(set) var isLoadingDiagnosticReport = false
    public private(set) var isStartingDecryptedBackup = false
    public private(set) var isSnoozingSubscriptionAlert = false
    public private(set) var isSavingSubscriptionExpiryDate = false
    public private(set) var isLoggingOut = false
    /// 전체 복호화 백업 진행 상태입니다. 실행 전에는 `nil`입니다.
    public private(set) var decryptedBackupProgress: SafetyDecryptedBackupProgress?
    /// 마지막 전체 복호화 백업 결과입니다.
    public private(set) var decryptedBackupResult: SafetyDecryptedBackupResult?
    /// 목적지에 같은 이름이 있을 때의 처리 정책입니다.
    public private(set) var decryptedBackupConflictPolicy: TransferConflictPolicy = .keepBoth
    public private(set) var errorMessage: String?
    public private(set) var statusMessage: String?
    /// 새 버전 확인 결과 안내 문구입니다. 확인 전에는 `nil`입니다.
    public private(set) var updateStatusText: String?
    public private(set) var isCheckingForUpdate = false
    /// 버전 고르기 화면의 목록입니다. 새것이 먼저입니다.
    public private(set) var releases: [AppRelease] = []
    /// 목록이 비었거나 불러오지 못한 까닭입니다.
    public private(set) var releaseListMessage: String?
    public private(set) var isInstallingRelease = false
    /// SideStore로 넘기지 못한 까닭입니다.
    public private(set) var releaseInstallMessage: String?

    @ObservationIgnored
    private let actions: SafetyActions

    public init(
        actions: SafetyActions = .mock,
        settings: SafetySettings = SafetySettings()
    ) {
        self.actions = actions
        self.settings = settings
    }

    /// 스냅샷 목록과 구독 상태를 함께 불러옵니다.
    public func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            snapshots = try await actions.loadSnapshots()
            subscriptionStatus = try await actions.loadSubscriptionStatus()
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "안전장치 정보를 불러오지 못했어요.")
        }
    }

    /// 수동 백업 스냅샷을 만듭니다.
    public func createSnapshot() async {
        guard !isCreatingSnapshot else { return }
        isCreatingSnapshot = true
        defer { isCreatingSnapshot = false }
        do {
            snapshots = try await actions.createSnapshot()
            statusMessage = "백업 스냅샷을 만들었어요."
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "백업 스냅샷을 만들지 못했어요.")
        }
    }

    /// 확인 창을 거친 뒤 스냅샷으로 되돌립니다. 실패하면 지금 상태를 그대로 둡니다.
    public func restoreSnapshot(_ snapshot: SafetySnapshot) async {
        guard !isRestoringSnapshot, !isCreatingSnapshot else { return }
        isRestoringSnapshot = true
        defer { isRestoringSnapshot = false }
        do {
            settings = try await actions.restoreSnapshot(snapshot.id)
            statusMessage = "백업한 때로 되돌렸어요. 되돌리기 직전 상태도 백업해 두었어요."
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "되돌리지 못했어요. 지금 설정은 그대로 있어요.")
        }
        if let latest = try? await actions.loadSnapshots() {
            snapshots = latest
        }
    }

    /// 마스킹된 진단 리포트를 불러와 미리보기에 채웁니다.
    public func loadDiagnosticReport() async {
        guard !isLoadingDiagnosticReport else { return }
        isLoadingDiagnosticReport = true
        defer { isLoadingDiagnosticReport = false }
        do {
            diagnosticReportText = try await actions.loadDiagnosticReport()
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "진단 리포트를 만들지 못했어요.")
        }
    }

    /// 미리보기 중인 진단 리포트를 공유 경계로 넘깁니다.
    public func shareDiagnosticReport() async {
        guard let diagnosticReportText, !diagnosticReportText.isEmpty else {
            errorMessage = "먼저 진단 리포트를 만들어 주세요."
            return
        }
        do {
            try await actions.shareDiagnosticReport(diagnosticReportText)
            statusMessage = "진단 리포트를 공유할 준비가 됐어요."
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "진단 리포트를 공유하지 못했어요.")
        }
    }

    /// 기기 안에 남는 활동 로그를 지우고 미리보기를 비웁니다.
    public func clearActivityLog() async {
        await actions.clearActivityLog()
        diagnosticReportText = nil
        statusMessage = "활동 로그를 지웠어요."
    }

    /// 최신 릴리즈를 확인해 새 버전 안내 문구를 채웁니다.
    public func checkForUpdate() async {
        guard !isCheckingForUpdate else { return }
        isCheckingForUpdate = true
        defer { isCheckingForUpdate = false }
        updateStatusText = await actions.loadUpdateStatus()
    }

    /// 전체 복호화 백업 계획을 불러옵니다.
    public func loadDecryptedBackupPlan() async {
        do {
            decryptedBackupPlan = try await actions.loadDecryptedBackupPlan()
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "복호화 백업 계획을 불러오지 못했어요.")
        }
    }

    /// 구독 알림을 내일 아침 9시로 미룹니다.
    public func snoozeSubscriptionAlert() async {
        guard !isSnoozingSubscriptionAlert else { return }
        isSnoozingSubscriptionAlert = true
        defer { isSnoozingSubscriptionAlert = false }
        do {
            if let until = try await actions.snoozeSubscriptionAlert() {
                subscriptionStatus.snoozedUntil = until
                statusMessage = "내일 아침 9시에 다시 알려드릴게요."
            } else {
                errorMessage = "미룰 구독 알림이 없어요."
            }
        } catch {
            errorMessage = Self.koreanMessage(
                for: error,
                fallback: "알림을 미루지 못했어요."
            )
        }
    }

    /// 사용자가 입력한 Google One 종료일을 저장합니다.
    ///
    /// `nil`이면 종료일을 지웁니다. 저장 뒤 구독 알림 평가가 다시
    /// 실행되므로, 갱신된 상태로 화면을 교체합니다.
    public func saveSubscriptionExpiryDate(_ expiryDate: Date?) async {
        guard !isSavingSubscriptionExpiryDate else { return }
        isSavingSubscriptionExpiryDate = true
        defer { isSavingSubscriptionExpiryDate = false }
        do {
            subscriptionStatus = try await actions.saveSubscriptionExpiryDate(expiryDate)
            statusMessage = expiryDate == nil
                ? "구독 종료일을 지웠어요. 종료 알림도 해제했어요."
                : "구독 종료일을 저장했어요. 종료 7일 전과 종료일에 알려드릴게요."
        } catch {
            errorMessage = Self.koreanMessage(
                for: error,
                fallback: "구독 종료일을 저장하지 못했어요."
            )
        }
    }

    /// 전체 복호화 백업을 시작합니다. 계획이 없으면 먼저 불러옵니다.
    public func startDecryptedBackup() async {
        guard !isStartingDecryptedBackup else { return }
        if decryptedBackupPlan == nil {
            await loadDecryptedBackupPlan()
        }
        // 계획을 불러오지 못했으면 그 이유를 이미 알렸습니다.
        guard let plan = decryptedBackupPlan else { return }
        guard !plan.isEmpty else {
            errorMessage = "백업할 항목이 없어요."
            return
        }
        isStartingDecryptedBackup = true
        decryptedBackupResult = nil
        decryptedBackupProgress = SafetyDecryptedBackupProgress(
            totalFileCount: plan.itemCount,
            totalBytes: plan.totalBytes
        )
        defer { isStartingDecryptedBackup = false }
        do {
            if let runDecryptedBackup = actions.runDecryptedBackup {
                let result = try await runDecryptedBackup(
                    decryptedBackupConflictPolicy
                ) { [weak self] progress in
                    self?.decryptedBackupProgress = progress
                }
                decryptedBackupResult = result
                if result.wasCancelled {
                    statusMessage = "전체 복호화 백업을 취소했어요."
                } else if result.failureCount > 0 {
                    statusMessage = nil
                    errorMessage = "파일 \(result.failureCount)개를 백업하지 못했어요. 다시 시작해 주세요."
                } else {
                    statusMessage = "전체 복호화 백업을 마쳤어요."
                }
            } else {
                try await actions.startDecryptedBackup()
                statusMessage = "전체 복호화 백업을 시작했어요."
            }
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "복호화 백업을 끝내지 못했어요.")
        }
    }

    /// 진행 중인 전체 복호화 백업을 취소합니다.
    public func cancelDecryptedBackup() async {
        guard isStartingDecryptedBackup else { return }
        await actions.cancelDecryptedBackup()
    }

    /// 로그아웃 버튼을 보여줄지 여부입니다.
    public var canLogout: Bool {
        actions.logout != nil
    }

    /// 로그아웃합니다. 성공하면 앱 루트가 초기 설정 화면으로 돌아갑니다.
    public func logout() async {
        guard let logout = actions.logout, !isLoggingOut else { return }
        isLoggingOut = true
        defer { isLoggingOut = false }
        do {
            try await logout()
        } catch {
            errorMessage = Self.koreanMessage(
                for: error,
                fallback: "로그아웃하지 못했어요. 잠시 후 다시 시도해 주세요."
            )
        }
    }

    /// 백업 충돌 정책을 바꿉니다.
    public func setDecryptedBackupConflictPolicy(_ policy: TransferConflictPolicy) {
        decryptedBackupConflictPolicy = policy
    }

    /// 설정을 바꾸고 저장합니다. 저장에 실패하면 이전 값으로 되돌립니다.
    public func updateSettings(_ newSettings: SafetySettings) async {
        let previous = settings
        settings = newSettings
        do {
            try await actions.saveSettings(newSettings)
        } catch {
            settings = previous
            errorMessage = Self.koreanMessage(for: error, fallback: "설정을 저장하지 못했어요.")
        }
    }
}

/// 버전 고르기입니다.
@MainActor
public extension SafetyViewModel {
    /// 지금 쓰는 앱의 버전과 빌드 번호입니다.
    var currentRelease: AppReleaseNumber? {
        AppBuildInfo(infoDictionary: Bundle.main.infoDictionary).releaseNumber
    }

    func loadReleases() async {
        releaseListMessage = nil
        do {
            releases = try await actions.loadReleases()
            if releases.isEmpty {
                releaseListMessage = "설치할 수 있는 버전이 없어요."
            }
        } catch {
            // 화면을 떠나 취소된 것은 알리지 않습니다.
            guard !Task.isCancelled else { return }
            releaseListMessage = Self.koreanMessage(for: error, fallback: "버전 목록을 불러오지 못했어요.")
        }
    }

    func installRelease(_ release: AppRelease) async {
        guard !isInstallingRelease else { return }
        isInstallingRelease = true
        defer { isInstallingRelease = false }
        do {
            if try await !actions.installRelease(release) {
                releaseInstallMessage = "SideStore를 열 수 없어서 릴리스 페이지를 열었어요. SideStore가 설치되어 있는지 확인해 주세요."
            }
        } catch {
            releaseInstallMessage = "지금 상태를 백업하지 못해서 설치를 시작하지 않았어요. "
                + Self.koreanMessage(for: error, fallback: "잠시 뒤 다시 시도해 주세요.")
        }
    }

    func dismissReleaseInstallMessage() {
        releaseInstallMessage = nil
    }
}

/// 설정 바꾸기와 안내 닫기입니다.
@MainActor
public extension SafetyViewModel {
    func setBiometricLockEnabled(_ isEnabled: Bool) async {
        var newSettings = settings
        newSettings.isBiometricLockEnabled = isEnabled
        await updateSettings(newSettings)
    }

    func setAutoLockInterval(_ interval: AutoLockInterval) async {
        var newSettings = settings
        newSettings.autoLockInterval = interval
        await updateSettings(newSettings)
    }

    func setTheme(_ theme: SafetyTheme) async {
        var newSettings = settings
        newSettings.theme = theme
        await updateSettings(newSettings)
    }

    func setFontSize(_ fontSize: SafetyFontSize) async {
        var newSettings = settings
        newSettings.fontSize = fontSize
        await updateSettings(newSettings)
    }

    func setNoteAutoHideSeconds(_ seconds: Int) async {
        var newSettings = settings
        newSettings.noteAutoHideSeconds = SafetySettings.noteAutoHideOptions.contains(seconds)
            ? seconds
            : settings.noteAutoHideSeconds
        await updateSettings(newSettings)
    }

    func setReceivesTestReleases(_ isEnabled: Bool) async {
        updateStatusText = nil
        releases = []
        var newSettings = settings
        newSettings.receivesTestReleases = isEnabled
        await updateSettings(newSettings)
    }

    func dismissError() {
        errorMessage = nil
    }

    func dismissStatus() {
        statusMessage = nil
    }

    /// 오류를 한국어 문구로 바꿉니다. 원본 오류에 식별자가 섞일 수 있어
    /// `LocalizedError` 설명이 한국어를 포함할 때만 그대로 씁니다.
    internal static func koreanMessage(for error: Error, fallback: String) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           description.unicodeScalars.contains(where: { (0xAC00 ... 0xD7A3).contains($0.value) })
        {
            return description
        }
        return fallback
    }
}

// swiftlint:enable opening_brace
