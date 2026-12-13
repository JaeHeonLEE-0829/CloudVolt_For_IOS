// swiftlint:disable file_length
import Foundation
import Observation

/// M7(압축 해제·무결성 검증·MEGA 마이그레이션) 화면이 바깥 세상과 닿는
/// 지점을 클로저로 주입받는 구조입니다.
///
/// 코어(`VaultArchive`/검증/MEGA) API가 병렬 구현 중이라, 이 파일은 UI 자체
/// 모델만으로 독립 동작합니다. 코디네이터가 실제 엔진을 어댑터로 연결할 때
/// 이 클로저들을 채워 넣으면 됩니다. 기본값은 목 동작(`ArchiveVerifyMegaMock`)
/// 이라 실제 계정 없이도 화면 흐름을 확인할 수 있습니다.
///
/// 보안: 압축 비밀번호는 `ArchiveExtractRequest.password`로만 전달되며,
/// 오류 메시지·로그·내보내기 텍스트에 평문으로 넣지 마세요. 진행 콜백은
/// `@MainActor`라 어댑터가 어느 큐에서든 `await`로 호출하면 됩니다.
public struct ArchiveVerifyMegaActions: Sendable {
    /// 압축 파일 내부 항목 미리보기를 불러옵니다.
    public var loadArchivePreview: @Sendable (_ source: ArchiveExtractSource) async throws -> [ArchivePreviewEntry]
    /// 압축 해제를 실행합니다. 단계·진행률은 콜백으로 보고합니다.
    public var startExtraction: @Sendable (
        _ request: ArchiveExtractRequest,
        _ progress: @escaping @MainActor @Sendable (ArchiveExtractProgress) -> Void
    ) async throws -> Void
    /// 무결성 검증을 실행하고 항목별 결과를 돌려줍니다.
    public var runVerification: @Sendable (
        _ level: IntegrityVerifyLevel,
        _ progress: @escaping @MainActor @Sendable (IntegrityVerifyProgress) -> Void
    ) async throws -> [IntegrityResultEntry]
    /// MEGA 연결·항목 스냅샷을 불러옵니다.
    public var megaSnapshot: @Sendable () async -> MegaMigrationSnapshot
    /// MEGA 계정을 연결합니다(자격 증명 입력은 어댑터/연결 화면 몫입니다).
    public var connectMega: @Sendable () async throws -> Void
    /// MEGA 연결을 해제합니다.
    public var disconnectMega: @Sendable () async -> Void
    /// 선택한 MEGA 항목 마이그레이션을 시작합니다.
    public var startMegaMigration: @Sendable (_ itemIDs: [String]) async -> Void
    /// 진행 중인 마이그레이션을 일시정지합니다.
    public var pauseMegaMigration: @Sendable () async -> Void
    /// 일시정지한 마이그레이션을 재개합니다.
    public var resumeMegaMigration: @Sendable () async -> Void
    /// 실패한 항목 하나를 다시 시도합니다.
    public var retryMegaItem: @Sendable (_ itemID: String) async -> Void
    /// 실패한 항목을 모두 다시 시도합니다.
    public var retryFailedMegaItems: @Sendable () async -> Void

    public init(
        loadArchivePreview: @escaping @Sendable (ArchiveExtractSource) async throws -> [ArchivePreviewEntry] = { _ in [] },
        startExtraction: @escaping @Sendable (
            ArchiveExtractRequest,
            @escaping @MainActor @Sendable (ArchiveExtractProgress) -> Void
        ) async throws -> Void = { _, _ in },
        runVerification: @escaping @Sendable (
            IntegrityVerifyLevel,
            @escaping @MainActor @Sendable (IntegrityVerifyProgress) -> Void
        ) async throws -> [IntegrityResultEntry] = { _, _ in [] },
        megaSnapshot: @escaping @Sendable () async -> MegaMigrationSnapshot = { MegaMigrationSnapshot() },
        connectMega: @escaping @Sendable () async throws -> Void = {},
        disconnectMega: @escaping @Sendable () async -> Void = {},
        startMegaMigration: @escaping @Sendable ([String]) async -> Void = { _ in },
        pauseMegaMigration: @escaping @Sendable () async -> Void = {},
        resumeMegaMigration: @escaping @Sendable () async -> Void = {},
        retryMegaItem: @escaping @Sendable (String) async -> Void = { _ in },
        retryFailedMegaItems: @escaping @Sendable () async -> Void = {}
    ) {
        self.loadArchivePreview = loadArchivePreview
        self.startExtraction = startExtraction
        self.runVerification = runVerification
        self.megaSnapshot = megaSnapshot
        self.connectMega = connectMega
        self.disconnectMega = disconnectMega
        self.startMegaMigration = startMegaMigration
        self.pauseMegaMigration = pauseMegaMigration
        self.resumeMegaMigration = resumeMegaMigration
        self.retryMegaItem = retryMegaItem
        self.retryFailedMegaItems = retryFailedMegaItems
    }
}

// MARK: - 압축 해제 모델

/// 해제 대상 압축 파일입니다. `id`는 UI 식별자이며 화면 오류에 노출하지 않습니다.
public struct ArchiveExtractSource: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var sizeBytes: Int64
    /// 암호가 걸린 압축 파일인지 여부입니다(미리보기 후 확정될 수 있습니다).
    public var isPasswordProtected: Bool

    public init(id: String, name: String, sizeBytes: Int64, isPasswordProtected: Bool = false) {
        self.id = id
        self.name = name
        self.sizeBytes = sizeBytes
        self.isPasswordProtected = isPasswordProtected
    }

    /// 확장자를 뺀 파일 이름입니다(자동 폴더 이름 후보).
    public var baseName: String {
        (name as NSString).deletingPathExtension
    }
}

/// 압축 파일 내부 항목 미리보기 한 줄입니다.
public struct ArchivePreviewEntry: Equatable, Identifiable, Sendable {
    public var id: String
    /// 압축 내부 상대 경로입니다.
    public var path: String
    public var isDirectory: Bool
    public var sizeBytes: Int64
    public var isEncrypted: Bool

    public init(
        id: String,
        path: String,
        isDirectory: Bool = false,
        sizeBytes: Int64 = 0,
        isEncrypted: Bool = false
    ) {
        self.id = id
        self.path = path
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.isEncrypted = isEncrypted
    }

    public var name: String {
        (path as NSString).lastPathComponent
    }

    /// Zip Slip(상위 폴더 탈출·절대 경로) 여부입니다. 안전하지 않으면 해제를 막습니다.
    public var isSafePath: Bool {
        !path.hasPrefix("/")
            && !path.split(separator: "/").contains("..")
            && !path.contains("\\..\\")
    }
}

/// 해제 파이프라인 단계입니다. `받는 중 → 확인 중 → 암호 → 푸는 중 → 정리 → 올리는 중`
public enum ArchiveExtractPhase: String, CaseIterable, Equatable, Sendable {
    case idle
    case receiving
    case checking
    case password
    case extracting
    case tidying
    case uploading
    case completed
    case failed
    case cancelled

    /// 파이프라인 6단계(표시 순서)입니다.
    public static var pipeline: [ArchiveExtractPhase] {
        [.receiving, .checking, .password, .extracting, .tidying, .uploading]
    }

    public var koreanTitle: String {
        switch self {
        case .idle: "대기 중"
        case .receiving: "받는 중"
        case .checking: "확인 중"
        case .password: "암호"
        case .extracting: "푸는 중"
        case .tidying: "정리"
        case .uploading: "올리는 중"
        case .completed: "완료"
        case .failed: "실패"
        case .cancelled: "취소됨"
        }
    }

    public var isRunning: Bool {
        Self.pipeline.contains(self)
    }

    /// 파이프라인 안에서의 위치(0부터)입니다. 단계 밖이면 `nil`입니다.
    public var pipelineIndex: Int? {
        Self.pipeline.firstIndex(of: self)
    }
}

/// 파일명 인코딩 선택입니다(구형 ZIP 한글/일본어 깨짐 방지).
public enum ArchiveFilenameEncoding: String, CaseIterable, Equatable, Identifiable, Sendable {
    case automatic
    case cp949
    case shiftJIS
    case utf8

    public var id: String { rawValue }

    public var koreanTitle: String {
        switch self {
        case .automatic: "자동"
        case .cp949: "한국어 (CP949)"
        case .shiftJIS: "일본어 (Shift-JIS)"
        case .utf8: "UTF-8"
        }
    }
}

/// 폴더 감싸기 방식입니다.
public enum ArchiveFolderWrapMode: String, CaseIterable, Equatable, Identifiable, Sendable {
    /// 단일 루트 폴더가 아니면 압축 파일명 폴더를 만듭니다.
    case automatic
    case customName
    /// 현재 폴더에 바로 풉니다.
    case none

    public var id: String { rawValue }

    public var koreanTitle: String {
        switch self {
        case .automatic: "자동"
        case .customName: "직접 이름 지정"
        case .none: "현재 폴더에 바로 풀기"
        }
    }
}

/// 해제 후 원본 압축 파일 처리입니다. 휴지통 이동은 업로드 100% 확인 후에만 합니다.
public enum ArchiveOriginalDisposition: String, CaseIterable, Equatable, Identifiable, Sendable {
    case keep
    case trash

    public var id: String { rawValue }

    public var koreanTitle: String {
        switch self {
        case .keep: "그대로 두기"
        case .trash: "휴지통으로 보내기"
        }
    }
}

/// 같은 이름 항목이 이미 있을 때의 처리입니다.
public enum ArchiveConflictPolicy: String, CaseIterable, Equatable, Identifiable, Sendable {
    case ask
    case skip
    case keepBoth
    case overwrite

    public var id: String { rawValue }

    public var koreanTitle: String {
        switch self {
        case .ask: "물어보기"
        case .skip: "건너뛰기"
        case .keepBoth: "둘 다 유지"
        case .overwrite: "덮어쓰기"
        }
    }
}

/// 해제 실행 요청입니다. `password`는 평문이므로 로그·설명 문자열에 넣지 마세요.
public struct ArchiveExtractRequest: Sendable {
    public var source: ArchiveExtractSource
    public var encoding: ArchiveFilenameEncoding
    public var wrapMode: ArchiveFolderWrapMode
    /// 실제로 만들 폴더 이름입니다. 바로 풀기면 `nil`입니다.
    public var destinationFolderName: String?
    public var originalDisposition: ArchiveOriginalDisposition
    public var conflictPolicy: ArchiveConflictPolicy
    /// 사용자가 입력한 압축 비밀번호입니다. 암호가 없으면 `nil`입니다.
    public var password: String?
    /// 비밀번호 금고(Keychain)에 저장할지 여부입니다.
    public var savePasswordToVault: Bool

    public init(
        source: ArchiveExtractSource,
        encoding: ArchiveFilenameEncoding,
        wrapMode: ArchiveFolderWrapMode,
        destinationFolderName: String?,
        originalDisposition: ArchiveOriginalDisposition,
        conflictPolicy: ArchiveConflictPolicy,
        password: String?,
        savePasswordToVault: Bool
    ) {
        self.source = source
        self.encoding = encoding
        self.wrapMode = wrapMode
        self.destinationFolderName = destinationFolderName
        self.originalDisposition = originalDisposition
        self.conflictPolicy = conflictPolicy
        self.password = password
        self.savePasswordToVault = savePasswordToVault
    }

    /// 비밀번호를 가린 요약입니다. 진단·표시에 이 값만 쓰세요.
    public var redactedSummary: String {
        let folder = destinationFolderName ?? "현재 폴더"
        let passwordState = password == nil ? "암호 없음" : "암호 입력됨(가려짐)"
        return "\(source.name) → \(folder) · \(encoding.koreanTitle) · \(passwordState)"
    }
}

/// 해제 진행 보고입니다.
public struct ArchiveExtractProgress: Equatable, Sendable {
    public var phase: ArchiveExtractPhase
    /// 전체 진행률(0...1)입니다.
    public var fraction: Double
    public var currentEntryName: String?

    public init(phase: ArchiveExtractPhase, fraction: Double, currentEntryName: String? = nil) {
        self.phase = phase
        self.fraction = min(1, max(0, fraction))
        self.currentEntryName = currentEntryName
    }
}

// MARK: - 무결성 검증 모델

/// 3단계 검증 수준입니다.
public enum IntegrityVerifyLevel: String, CaseIterable, Equatable, Identifiable, Sendable {
    /// 파일 수·크기 비교(가장 빠름).
    case size
    /// 메타데이터·해시 빠른 비교.
    case quick
    /// 실제 복호화 다운로드 검증(가장 확실함).
    case download

    public var id: String { rawValue }

    public var koreanTitle: String {
        switch self {
        case .size: "크기 비교"
        case .quick: "빠른 검증"
        case .download: "다운로드 검증"
        }
    }

    public var koreanDescription: String {
        switch self {
        case .size: "파일 수와 크기를 비교해요. 가장 빠르지만 내용 손상은 못 찾아요."
        case .quick: "메타데이터와 해시를 빠르게 비교해요. 대부분의 문제를 찾아요."
        case .download: "실제로 복호화해 내려받아 확인해요. 가장 확실하지만 시간과 데이터가 많이 들어요."
        }
    }
}

/// 검증 항목 상태입니다.
public enum IntegrityResultStatus: String, CaseIterable, Equatable, Sendable {
    case ok
    case missing
    case mismatch
    case error

    public var koreanTitle: String {
        switch self {
        case .ok: "정상"
        case .missing: "누락"
        case .mismatch: "불일치"
        case .error: "오류"
        }
    }
}

/// 검증 결과 한 줄입니다. 경로는 복호화된 사용자 경로만 담습니다.
public struct IntegrityResultEntry: Equatable, Identifiable, Sendable {
    public var id: String
    public var path: String
    public var status: IntegrityResultStatus
    /// 사용자에게 보여줄 수 있는 한국어 부연 설명입니다(식별자·토큰 금지).
    public var detail: String?

    public init(id: String, path: String, status: IntegrityResultStatus, detail: String? = nil) {
        self.id = id
        self.path = path
        self.status = status
        self.detail = detail
    }
}

/// 검증 진행 보고입니다.
public struct IntegrityVerifyProgress: Equatable, Sendable {
    public var checkedCount: Int
    public var totalCount: Int
    public var currentPath: String?

    public init(checkedCount: Int, totalCount: Int, currentPath: String? = nil) {
        self.checkedCount = max(0, checkedCount)
        self.totalCount = max(0, totalCount)
        self.currentPath = currentPath
    }

    public var fraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1, Double(checkedCount) / Double(totalCount))
    }
}

/// 검증 결과 요약입니다.
public struct IntegrityVerifySummary: Equatable, Sendable {
    public var okCount = 0
    public var missingCount = 0
    public var mismatchCount = 0
    public var errorCount = 0

    public init(results: [IntegrityResultEntry] = []) {
        for result in results {
            switch result.status {
            case .ok: okCount += 1
            case .missing: missingCount += 1
            case .mismatch: mismatchCount += 1
            case .error: errorCount += 1
            }
        }
    }

    public var totalCount: Int { okCount + missingCount + mismatchCount + errorCount }
    public var problemCount: Int { missingCount + mismatchCount + errorCount }
}

// MARK: - MEGA 마이그레이션 모델

/// MEGA 연결 상태입니다.
public enum MegaConnectionState: String, Equatable, Sendable {
    case disconnected
    case connecting
    case connected

    public var koreanTitle: String {
        switch self {
        case .disconnected: "연결 안 됨"
        case .connecting: "연결 중"
        case .connected: "연결됨"
        }
    }
}

/// 마이그레이션 항목 상태입니다.
public enum MegaMigrationItemState: String, Equatable, Sendable {
    case waiting
    case running
    case paused
    case waitingQuota
    case failed
    case completed
    case skipped

    public var koreanTitle: String {
        switch self {
        case .waiting: "대기 중"
        case .running: "가져오는 중"
        case .paused: "일시정지"
        case .waitingQuota: "할당량 대기"
        case .failed: "실패"
        case .completed: "완료"
        case .skipped: "건너뜀"
        }
    }
}

/// MEGA 쪽 항목 한 줄입니다.
public struct MegaMigrationItem: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// MEGA 안에서의 경로입니다. 루트 항목은 `/이름` 형태입니다.
    public var path: String
    public var isDirectory: Bool
    public var sizeBytes: Int64
    public var state: MegaMigrationItemState
    /// 항목 진행률(0...1)입니다.
    public var progress: Double
    /// 사용자에게 보여줄 수 있는 한국어 오류입니다(식별자·토큰 금지).
    public var errorMessage: String?

    public init(
        id: String,
        name: String,
        path: String,
        isDirectory: Bool = false,
        sizeBytes: Int64 = 0,
        state: MegaMigrationItemState = .waiting,
        progress: Double = 0,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.state = state
        self.progress = min(1, max(0, progress))
        self.errorMessage = errorMessage
    }

    /// 루트 바로 아래 항목인지 여부입니다.
    public var isRootLevel: Bool {
        path.split(separator: "/").count <= 1
    }
}

/// MEGA 스냅샷입니다. 어댑터가 엔진 상태를 이 형태로 바꿔 돌려줍니다.
public struct MegaMigrationSnapshot: Equatable, Sendable {
    public var connection: MegaConnectionState
    /// 표시용 계정 이름입니다. 이메일 전체를 넣지 말고 가린 값을 쓰세요.
    public var accountLabel: String?
    public var items: [MegaMigrationItem]
    public var isPaused: Bool
    /// 할당량 대기 해제 예정 시각입니다. 대기 중이 아니면 `nil`입니다.
    public var quotaWaitUntil: Date?

    public init(
        connection: MegaConnectionState = .disconnected,
        accountLabel: String? = nil,
        items: [MegaMigrationItem] = [],
        isPaused: Bool = false,
        quotaWaitUntil: Date? = nil
    ) {
        self.connection = connection
        self.accountLabel = accountLabel
        self.items = items
        self.isPaused = isPaused
        self.quotaWaitUntil = quotaWaitUntil
    }
}

// MARK: - 압축 해제 뷰 모델

/// 압축 해제 화면 뷰 모델입니다. SwiftUI를 import하지 않습니다.
@MainActor
@Observable
public final class ArchiveExtractViewModel {
    /// 비밀번호 금고 규칙상 비밀번호 최대 길이입니다.
    public nonisolated static let maxPasswordLength = 500

    public private(set) var source: ArchiveExtractSource?
    public private(set) var phase: ArchiveExtractPhase = .idle
    public private(set) var entries: [ArchivePreviewEntry] = []
    public private(set) var previewLoaded = false
    public private(set) var isLoadingPreview = false
    public private(set) var progress: Double = 0
    public private(set) var currentEntryName: String?
    public private(set) var errorMessage: String?
    public private(set) var noticeMessage: String?

    public var encoding: ArchiveFilenameEncoding = .automatic
    public var wrapMode: ArchiveFolderWrapMode = .automatic
    public var customFolderName = ""
    public var originalDisposition: ArchiveOriginalDisposition = .keep
    public var conflictPolicy: ArchiveConflictPolicy = .ask
    /// 입력 중인 압축 비밀번호입니다. 로그에 남기지 마세요.
    public var password = ""
    /// 비밀번호 금고에 저장할지 여부입니다.
    public var savePasswordToVault = false

    @ObservationIgnored
    let actions: ArchiveVerifyMegaActions
    @ObservationIgnored
    private var runningTask: Task<Void, Never>?

    /// 대상 압축 파일은 생성 후 `configure(source:)`로 지정합니다.
    public nonisolated init(actions: ArchiveVerifyMegaActions = .mock) {
        self.actions = actions
    }

    deinit {
        runningTask?.cancel()
    }

    /// 암호 입력이 필요한지 여부입니다(원본 표시 또는 암호 걸린 항목 존재).
    public var requiresPassword: Bool {
        (source?.isPasswordProtected ?? false) || entries.contains(where: \.isEncrypted)
    }

    public var unsafeEntryCount: Int {
        entries.count { !$0.isSafePath }
    }

    /// NFC·대소문자 정규화 시 겹치는 경로 쌍이 있는지 여부입니다.
    public var hasNormalizedNameConflict: Bool {
        var seen: Set<String> = []
        for entry in entries {
            let key = entry.path
                .precomposedStringWithCanonicalMapping
                .lowercased()
            if !seen.insert(key).inserted {
                return true
            }
        }
        return false
    }

    public var totalEntryBytes: Int64 {
        entries.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    /// 실제로 만들 폴더 이름입니다. 바로 풀기면 `nil`입니다.
    public var destinationFolderName: String? {
        switch wrapMode {
        case .none:
            return nil
        case .customName:
            let trimmed = customFolderName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCanonicalMapping
            return trimmed.isEmpty ? nil : trimmed
        case .automatic:
            if let singleRoot = singleRootFolderName {
                return singleRoot
            }
            return source?.baseName.precomposedStringWithCanonicalMapping
        }
    }

    private var singleRootFolderName: String? {
        let roots = Set(entries.compactMap { entry -> String? in
            let parts = entry.path.split(separator: "/")
            guard parts.count > 1 else { return nil }
            return String(parts[0])
        })
        let hasRootFile = entries.contains { !$0.path.contains("/") && !$0.isDirectory }
        guard roots.count == 1, !hasRootFile else { return nil }
        return roots.first
    }

    /// 시작을 막는 한국어 사유 목록입니다. 비어 있으면 시작할 수 있습니다.
    public var validationIssues: [String] {
        var issues: [String] = []
        if source == nil {
            issues.append("압축 파일을 먼저 선택해 주세요.")
        } else if !previewLoaded {
            issues.append("미리보기를 불러온 뒤 시작할 수 있어요.")
        } else if entries.isEmpty {
            issues.append("압축 파일 안에 항목이 없어요.")
        }
        if unsafeEntryCount > 0 {
            issues.append("안전하지 않은 경로 항목이 \(unsafeEntryCount)개 있어 해제를 막았어요.")
        }
        if hasNormalizedNameConflict {
            issues.append("이름이 겹치는 항목이 있어 해제를 막았어요. 인코딩을 바꿔 보세요.")
        }
        if wrapMode == .customName {
            let name = customFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                issues.append("만들 폴더 이름을 입력해 주세요.")
            } else if name.contains("/") || name == "." || name == ".." {
                issues.append("폴더 이름에 경로 구분자를 쓸 수 없어요.")
            }
        }
        if requiresPassword, password.isEmpty {
            issues.append("압축 비밀번호를 입력해 주세요.")
        }
        if password.count > Self.maxPasswordLength {
            issues.append("비밀번호는 최대 \(Self.maxPasswordLength)자까지 입력할 수 있어요.")
        }
        return issues
    }

    public var canStart: Bool {
        !phase.isRunning && !isLoadingPreview && validationIssues.isEmpty
    }

    /// 해제 대상을 지정하고 이전 상태를 비웁니다.
    public func configure(source: ArchiveExtractSource?) {
        runningTask?.cancel()
        runningTask = nil
        self.source = source
        phase = .idle
        entries = []
        previewLoaded = false
        progress = 0
        currentEntryName = nil
        errorMessage = nil
        noticeMessage = nil
        password = ""
    }

    /// 항목 미리보기를 불러옵니다.
    public func loadPreview() async {
        guard let source, !isLoadingPreview else { return }
        isLoadingPreview = true
        errorMessage = nil
        defer { isLoadingPreview = false }
        do {
            entries = try await actions.loadArchivePreview(source)
            previewLoaded = true
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "압축 파일 내용을 읽지 못했어요. 파일이 손상됐는지 확인해 주세요."
        }
    }

    /// 해제를 시작합니다. 진행은 `phase`/`progress`로 반영됩니다.
    public func start() {
        guard canStart, let source else { return }
        let request = ArchiveExtractRequest(
            source: source,
            encoding: encoding,
            wrapMode: wrapMode,
            destinationFolderName: destinationFolderName,
            originalDisposition: originalDisposition,
            conflictPolicy: conflictPolicy,
            password: password.isEmpty ? nil : password,
            savePasswordToVault: savePasswordToVault && !password.isEmpty
        )
        errorMessage = nil
        noticeMessage = nil
        progress = 0
        phase = .receiving
        runningTask = Task { [weak self] in
            await self?.runExtraction(request)
        }
    }

    private func runExtraction(_ request: ArchiveExtractRequest) async {
        do {
            try await actions.startExtraction(request) { [weak self] update in
                self?.apply(update)
            }
            phase = .completed
            progress = 1
            currentEntryName = nil
            noticeMessage = originalDisposition == .trash
                ? "해제를 마쳤고 원본을 휴지통으로 보냈어요."
                : "해제를 마쳤어요."
        } catch is CancellationError {
            phase = .cancelled
            currentEntryName = nil
        } catch {
            phase = .failed
            currentEntryName = nil
            errorMessage = requiresPassword
                ? "압축을 풀지 못했어요. 비밀번호가 맞는지 확인해 주세요."
                : "압축을 풀지 못했어요. 연결을 확인하고 다시 시도해 주세요."
        }
        // 시도 후에는 입력 비밀번호를 메모리에 남기지 않습니다.
        password = ""
        runningTask = nil
    }

    private func apply(_ update: ArchiveExtractProgress) {
        phase = update.phase
        progress = update.fraction
        currentEntryName = update.currentEntryName
    }

    /// 진행 중인 해제를 취소합니다.
    public func cancel() {
        guard phase.isRunning else { return }
        runningTask?.cancel()
    }

    /// 실행이 끝날 때까지 기다립니다(테스트·통합용).
    public func waitUntilFinished() async {
        await runningTask?.value
    }

    public func dismissError() {
        errorMessage = nil
    }
}

// MARK: - 무결성 검증 뷰 모델

/// 무결성 검증 화면 뷰 모델입니다. SwiftUI를 import하지 않습니다.
@MainActor
@Observable
public final class IntegrityVerifyViewModel {
    public enum RunState: Equatable, Sendable {
        case idle
        case running
        case completed
        case cancelled
        case failed
    }

    /// 결과 목록 필터입니다.
    public enum ResultFilter: String, CaseIterable, Equatable, Identifiable, Sendable {
        case all
        case problems
        case ok

        public var id: String { rawValue }

        public var koreanTitle: String {
            switch self {
            case .all: "전체"
            case .problems: "문제만"
            case .ok: "정상만"
            }
        }
    }

    public var level: IntegrityVerifyLevel = .quick
    public var resultFilter: ResultFilter = .all
    public private(set) var state: RunState = .idle
    public private(set) var results: [IntegrityResultEntry] = []
    /// 결과를 만든 검증 수준입니다. 수준을 바꿔도 결과 해석이 흔들리지 않게 따로 둡니다.
    public private(set) var lastRunLevel: IntegrityVerifyLevel?
    public private(set) var checkedCount = 0
    public private(set) var totalCount = 0
    public private(set) var currentPath: String?
    public private(set) var errorMessage: String?

    @ObservationIgnored
    let actions: ArchiveVerifyMegaActions
    @ObservationIgnored
    private var runningTask: Task<Void, Never>?

    public nonisolated init(actions: ArchiveVerifyMegaActions = .mock) {
        self.actions = actions
    }

    deinit {
        runningTask?.cancel()
    }

    public var isRunning: Bool { state == .running }
    public var canRun: Bool { !isRunning }
    public var summary: IntegrityVerifySummary { IntegrityVerifySummary(results: results) }

    public var progress: Double {
        guard totalCount > 0 else { return state == .completed ? 1 : 0 }
        return min(1, Double(checkedCount) / Double(totalCount))
    }

    public var filteredResults: [IntegrityResultEntry] {
        switch resultFilter {
        case .all: results
        case .problems: results.filter { $0.status != .ok }
        case .ok: results.filter { $0.status == .ok }
        }
    }

    /// 선택한 수준으로 검증을 시작합니다.
    public func run() {
        guard canRun else { return }
        let runLevel = level
        state = .running
        errorMessage = nil
        checkedCount = 0
        totalCount = 0
        currentPath = nil
        runningTask = Task { [weak self] in
            await self?.runVerification(level: runLevel)
        }
    }

    private func runVerification(level runLevel: IntegrityVerifyLevel) async {
        do {
            let entries = try await actions.runVerification(runLevel) { [weak self] update in
                self?.checkedCount = update.checkedCount
                self?.totalCount = update.totalCount
                self?.currentPath = update.currentPath
            }
            results = entries
            lastRunLevel = runLevel
            checkedCount = max(checkedCount, entries.count)
            totalCount = max(totalCount, entries.count)
            currentPath = nil
            state = .completed
        } catch is CancellationError {
            currentPath = nil
            state = .cancelled
        } catch {
            currentPath = nil
            state = .failed
            errorMessage = "검증을 마치지 못했어요. 연결을 확인하고 다시 시도해 주세요."
        }
        runningTask = nil
    }

    /// 진행 중인 검증을 취소합니다. 이전 결과는 그대로 둡니다.
    public func cancel() {
        guard isRunning else { return }
        runningTask?.cancel()
    }

    /// 실행이 끝날 때까지 기다립니다(테스트·통합용).
    public func waitUntilFinished() async {
        await runningTask?.value
    }

    public func dismissError() {
        errorMessage = nil
    }

    /// 전체 목록 내보내기 텍스트입니다. 식별자·토큰은 담지 않습니다.
    public func exportText(now: Date = Date()) -> String {
        let summary = summary
        let levelTitle = (lastRunLevel ?? level).koreanTitle
        var lines = [
            "CloudVault 무결성 검증 결과",
            "검증 수준: \(levelTitle)",
            "생성 시각: \(now.formatted(date: .abbreviated, time: .shortened))",
            "정상 \(summary.okCount)개 · 누락 \(summary.missingCount)개 · "
                + "불일치 \(summary.mismatchCount)개 · 오류 \(summary.errorCount)개",
            "",
        ]
        if results.isEmpty {
            lines.append("검증 결과가 없어요.")
        } else {
            for result in results {
                var line = "[\(result.status.koreanTitle)] \(result.path)"
                if let detail = result.detail {
                    line += " — \(detail)"
                }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - MEGA 마이그레이션 뷰 모델

/// MEGA 마이그레이션 화면 뷰 모델입니다. SwiftUI를 import하지 않습니다.
@MainActor
@Observable
public final class MegaMigrationViewModel {
    public private(set) var snapshot = MegaMigrationSnapshot()
    public private(set) var selectedIDs: Set<String> = []
    public private(set) var isBusy = false
    public private(set) var errorMessage: String?

    /// 폴더만 보여줍니다.
    public var foldersOnly = false
    /// 루트 바로 아래 파일만 보여줍니다.
    public var rootFilesOnly = false

    @ObservationIgnored
    let actions: ArchiveVerifyMegaActions

    public nonisolated init(actions: ArchiveVerifyMegaActions = .mock) {
        self.actions = actions
    }

    public var connection: MegaConnectionState { snapshot.connection }
    public var isConnected: Bool { connection == .connected }
    public var isPaused: Bool { snapshot.isPaused }

    /// 옵션 필터를 적용한 목록입니다. 두 옵션을 함께 켜면 합집합을 보여줍니다.
    public var visibleItems: [MegaMigrationItem] {
        guard foldersOnly || rootFilesOnly else { return snapshot.items }
        return snapshot.items.filter { item in
            (foldersOnly && item.isDirectory)
                || (rootFilesOnly && !item.isDirectory && item.isRootLevel)
        }
    }

    public var selectedItems: [MegaMigrationItem] {
        snapshot.items.filter { selectedIDs.contains($0.id) }
    }

    public var failedItems: [MegaMigrationItem] {
        snapshot.items.filter { $0.state == .failed }
    }

    public var isMigrating: Bool {
        snapshot.items.contains { $0.state == .running || $0.state == .waitingQuota }
    }

    public var canStart: Bool {
        isConnected && !selectedIDs.isEmpty && !isBusy
    }

    /// 선택 항목 바이트 가중 진행률입니다. 크기를 모르면 항목 수로 계산합니다.
    public var overallProgress: Double {
        let items = selectedItems.isEmpty ? snapshot.items : selectedItems
        guard !items.isEmpty else { return 0 }
        let totalBytes = items.reduce(Int64(0)) { $0 + $1.sizeBytes }
        if totalBytes > 0 {
            let done = items.reduce(Double(0)) { $0 + Double($1.sizeBytes) * $1.progress }
            return min(1, done / Double(totalBytes))
        }
        return items.reduce(Double(0)) { $0 + $1.progress } / Double(items.count)
    }

    /// 할당량 대기 중인지 여부입니다.
    public var isWaitingQuota: Bool {
        snapshot.quotaWaitUntil != nil
            || snapshot.items.contains { $0.state == .waitingQuota }
    }

    /// 할당량 대기 안내 문구입니다. 대기 중이 아니면 `nil`입니다.
    public func quotaWaitText(now: Date = Date()) -> String? {
        guard isWaitingQuota else { return nil }
        guard let until = snapshot.quotaWaitUntil else {
            return "MEGA 할당량 제한으로 잠시 기다리고 있어요. 자동으로 다시 시작해요."
        }
        let seconds = max(0, Int(until.timeIntervalSince(now).rounded()))
        if seconds == 0 {
            return "할당량 대기가 끝나 곧 자동으로 다시 시작해요."
        }
        if seconds < 60 {
            return "MEGA 할당량 제한으로 약 \(seconds)초 뒤 자동으로 다시 시작해요."
        }
        return "MEGA 할당량 제한으로 약 \(seconds / 60)분 뒤 자동으로 다시 시작해요."
    }

    /// 스냅샷을 다시 불러오고 사라진 선택을 정리합니다.
    public func refresh() async {
        snapshot = await actions.megaSnapshot()
        let existing = Set(snapshot.items.map(\.id))
        selectedIDs.formIntersection(existing)
    }

    public func connect() async {
        guard !isBusy, connection != .connected else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await actions.connectMega()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = "MEGA에 연결하지 못했어요. 계정 정보를 확인해 주세요."
        }
        await refresh()
    }

    public func disconnect() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await actions.disconnectMega()
        selectedIDs = []
        await refresh()
    }

    public func toggleSelection(_ item: MegaMigrationItem) {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    /// 보이는 항목을 모두 선택합니다.
    public func selectAllVisible() {
        selectedIDs.formUnion(visibleItems.map(\.id))
    }

    public func clearSelection() {
        selectedIDs = []
    }

    /// 선택한 항목 마이그레이션을 시작합니다.
    public func startMigration() async {
        guard canStart else { return }
        isBusy = true
        defer { isBusy = false }
        // 스냅샷 순서를 유지해 어댑터에 넘깁니다.
        await actions.startMegaMigration(selectedItems.map(\.id))
        await refresh()
    }

    public func pause() async {
        guard isConnected, !isPaused else { return }
        await actions.pauseMegaMigration()
        await refresh()
    }

    public func resume() async {
        guard isConnected, isPaused else { return }
        await actions.resumeMegaMigration()
        await refresh()
    }

    public func retry(item: MegaMigrationItem) async {
        guard item.state == .failed else { return }
        await actions.retryMegaItem(item.id)
        await refresh()
    }

    public func retryFailed() async {
        guard isConnected, !failedItems.isEmpty else { return }
        await actions.retryFailedMegaItems()
        await refresh()
    }

    public func dismissError() {
        errorMessage = nil
    }
}
