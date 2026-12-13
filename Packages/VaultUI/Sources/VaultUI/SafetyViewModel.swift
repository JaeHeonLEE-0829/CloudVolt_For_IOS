// swiftlint:disable opening_brace
import Foundation
import Observation
import VaultCore

/// M8 안전장치 화면이 바깥 세상과 닿는 지점을 클로저로 주입받는 구조입니다.
///
/// 코어(`SafetyBackupStore`·`DiagnosticReportBuilder`·`SubscriptionMonitor`·
/// `makeDecryptedBackupPlan(items:)`) API가 병렬 구현 중이라, 이 파일은 UI
/// 표시 모델만으로 독립 동작합니다(M7 `ArchiveVerifyMegaActions`와 같은 패턴).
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

    public init(
        loadSnapshots: @escaping @Sendable () async throws -> [SafetySnapshot] = { [] },
        createSnapshot: @escaping @Sendable () async throws -> [SafetySnapshot] = { [] },
        loadDiagnosticReport: @escaping @Sendable () async throws -> String = { "" },
        shareDiagnosticReport: @escaping @Sendable (String) async throws -> Void = { _ in },
        loadSubscriptionStatus: @escaping @Sendable () async throws -> SafetySubscriptionStatus = {
            SafetySubscriptionStatus()
        },
        loadDecryptedBackupPlan: @escaping @Sendable () async throws -> SafetyDecryptedBackupPlan = {
            SafetyDecryptedBackupPlan()
        },
        startDecryptedBackup: @escaping @Sendable () async throws -> Void = {},
        saveSettings: @escaping @Sendable (SafetySettings) async throws -> Void = { _ in }
    ) {
        self.loadSnapshots = loadSnapshots
        self.createSnapshot = createSnapshot
        self.loadDiagnosticReport = loadDiagnosticReport
        self.shareDiagnosticReport = shareDiagnosticReport
        self.loadSubscriptionStatus = loadSubscriptionStatus
        self.loadDecryptedBackupPlan = loadDecryptedBackupPlan
        self.startDecryptedBackup = startDecryptedBackup
        self.saveSettings = saveSettings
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
            saveSettings: { _ in }
        )
    }
}

/// 백업 스냅샷 한 건의 표시 모델입니다(`BackupSnapshotMetadata` 매핑 대상).
public struct SafetySnapshot: Equatable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var reason: BackupReason
    public var sizeBytes: Int64
    public var fileCount: Int
    /// SHA-256 매니페스트 검증 통과 여부입니다.
    public var isVerified: Bool

    public init(
        id: String,
        createdAt: Date,
        reason: BackupReason,
        sizeBytes: Int64,
        fileCount: Int,
        isVerified: Bool
    ) {
        self.id = id
        self.createdAt = createdAt
        self.reason = reason
        self.sizeBytes = max(sizeBytes, 0)
        self.fileCount = max(fileCount, 0)
        self.isVerified = isVerified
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

    public init(
        alert: SubscriptionAlert = .none,
        endsAt: Date? = nil,
        usedBytes: Int64 = 0,
        totalBytes: Int64 = 0
    ) {
        self.alert = alert
        self.endsAt = endsAt
        self.usedBytes = max(usedBytes, 0)
        self.totalBytes = max(totalBytes, 0)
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

    /// 알림 자동 닫힘으로 고를 수 있는 값(초)입니다.
    public static let noteAutoHideOptions = [5, 10, 20, 30]

    public init(
        isBiometricLockEnabled: Bool = false,
        autoLockInterval: AutoLockInterval = .immediate,
        theme: SafetyTheme = .system,
        fontSize: SafetyFontSize = .normal,
        noteAutoHideSeconds: Int = 10
    ) {
        self.isBiometricLockEnabled = isBiometricLockEnabled
        self.autoLockInterval = autoLockInterval
        self.theme = theme
        self.fontSize = fontSize
        self.noteAutoHideSeconds = Self.noteAutoHideOptions.contains(noteAutoHideSeconds)
            ? noteAutoHideSeconds
            : 10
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
    /// 구독 알림의 한국어 제목입니다.
    var safetyKoreanTitle: String {
        switch self {
        case .none: "구독 상태가 정상이에요"
        case .endingSoon: "구독이 곧 끝나요"
        case .ended: "구독이 끝났어요"
        case .quotaShrunk: "저장 용량이 줄었어요"
        case .overQuota: "저장 용량을 초과했어요"
        }
    }

    /// 구독 알림의 한국어 설명입니다.
    var safetyKoreanMessage: String {
        switch self {
        case .none:
            "지금은 알려드릴 구독 문제가 없어요."
        case let .endingSoon(daysLeft):
            "종료일까지 \(daysLeft)일 남았어요. 보관함 전체를 복호화해 로컬이나 외장 저장소에 백업해 두는 것을 권해요."
        case .ended:
            "구독이 종료됐어요. 파일이 지워지기 전에 전체 복호화 백업을 실행해 주세요."
        case .quotaShrunk:
            "전체 저장 용량이 이전보다 줄었어요. 사용량이 새 용량을 넘지 않는지 확인해 주세요."
        case .overQuota:
            "사용량이 저장 용량을 초과했어요. 업로드가 막힐 수 있으니 전체 복호화 백업을 권해요."
        }
    }
}

/// 목 데이터입니다. 실제 식별자·토큰을 담지 않습니다.
public enum SafetyMockData {
    public static var snapshots: [SafetySnapshot] {
        let now = Date()
        return [
            SafetySnapshot(
                id: "mock-snapshot-daily",
                createdAt: now.addingTimeInterval(-3_600),
                reason: .daily,
                sizeBytes: 2_097_152,
                fileCount: 12,
                isVerified: true
            ),
            SafetySnapshot(
                id: "mock-snapshot-manual",
                createdAt: now.addingTimeInterval(-86_400),
                reason: .manual,
                sizeBytes: 1_572_864,
                fileCount: 11,
                isVerified: true
            ),
            SafetySnapshot(
                id: "mock-snapshot-new-build",
                createdAt: now.addingTimeInterval(-172_800),
                reason: .newBuild,
                sizeBytes: 1_048_576,
                fileCount: 10,
                isVerified: false
            ),
        ]
    }

    public static let diagnosticReport = """
    CloudVault 진단 리포트 (민감정보 마스킹됨)
    앱 버전: 0.1.0
    계정: •••@•••
    Drive 폴더 ID: •••
    토큰: •••
    로컬 상태 파일: 정상
    """

    public static var subscriptionStatus: SafetySubscriptionStatus {
        SafetySubscriptionStatus(
            alert: .endingSoon(daysLeft: 5),
            endsAt: Date().addingTimeInterval(5 * 86_400),
            usedBytes: 1_610_612_736_000,
            totalBytes: 2_199_023_255_552
        )
    }

    public static let decryptedBackupPlan = SafetyDecryptedBackupPlan(
        itemCount: 1_248,
        totalBytes: 48_318_382_080,
        destinationDescription: "파일 앱에서 고른 폴더"
    )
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
    public private(set) var isLoadingDiagnosticReport = false
    public private(set) var isStartingDecryptedBackup = false
    public private(set) var errorMessage: String?
    public private(set) var statusMessage: String?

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

    /// 전체 복호화 백업 계획을 불러옵니다.
    public func loadDecryptedBackupPlan() async {
        do {
            decryptedBackupPlan = try await actions.loadDecryptedBackupPlan()
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "복호화 백업 계획을 불러오지 못했어요.")
        }
    }

    /// 전체 복호화 백업을 시작합니다. 계획이 없으면 먼저 불러옵니다.
    public func startDecryptedBackup() async {
        guard !isStartingDecryptedBackup else { return }
        if decryptedBackupPlan == nil {
            await loadDecryptedBackupPlan()
        }
        guard let plan = decryptedBackupPlan, !plan.isEmpty else {
            errorMessage = "백업할 항목이 없어요."
            return
        }
        isStartingDecryptedBackup = true
        defer { isStartingDecryptedBackup = false }
        do {
            try await actions.startDecryptedBackup()
            statusMessage = "전체 복호화 백업을 시작했어요."
        } catch {
            errorMessage = Self.koreanMessage(for: error, fallback: "복호화 백업을 시작하지 못했어요.")
        }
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

    public func setBiometricLockEnabled(_ isEnabled: Bool) async {
        var newSettings = settings
        newSettings.isBiometricLockEnabled = isEnabled
        await updateSettings(newSettings)
    }

    public func setAutoLockInterval(_ interval: AutoLockInterval) async {
        var newSettings = settings
        newSettings.autoLockInterval = interval
        await updateSettings(newSettings)
    }

    public func setTheme(_ theme: SafetyTheme) async {
        var newSettings = settings
        newSettings.theme = theme
        await updateSettings(newSettings)
    }

    public func setFontSize(_ fontSize: SafetyFontSize) async {
        var newSettings = settings
        newSettings.fontSize = fontSize
        await updateSettings(newSettings)
    }

    public func setNoteAutoHideSeconds(_ seconds: Int) async {
        var newSettings = settings
        newSettings.noteAutoHideSeconds = SafetySettings.noteAutoHideOptions.contains(seconds)
            ? seconds
            : settings.noteAutoHideSeconds
        await updateSettings(newSettings)
    }

    public func dismissError() {
        errorMessage = nil
    }

    public func dismissStatus() {
        statusMessage = nil
    }

    /// 오류를 한국어 문구로 바꿉니다. 원본 오류에 식별자가 섞일 수 있어
    /// `LocalizedError` 설명이 한국어를 포함할 때만 그대로 씁니다.
    static func koreanMessage(for error: Error, fallback: String) -> String {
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
