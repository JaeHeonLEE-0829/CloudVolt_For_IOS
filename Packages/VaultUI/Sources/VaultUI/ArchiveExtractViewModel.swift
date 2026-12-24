import Foundation
import Observation
import VaultCore

/// 압축 풀기 화면이 실제 보관함과 닿는 지점입니다.
public struct ArchiveExtractActions: Sendable {
    public typealias ProgressHandler = @MainActor @Sendable (ArchiveExtractProgress) -> Void

    /// 푼 뒤 크기의 상한입니다.
    public var maxExpandedBytes: Int64
    /// 압축 파일을 받아(처음 한 번만) 고른 인코딩으로 읽은 항목 목록을 돌려줍니다.
    public var loadEntries: @Sendable (
        _ item: VaultBrowserItem,
        _ encoding: ArchiveNameEncoding,
        _ progress: @escaping ProgressHandler
    ) async throws -> [ArchiveEntrySummary]
    /// 저장해 둔 압축 비밀번호입니다.
    public var passwordVault: ArchivePasswordVault
    /// 비밀번호가 맞는지 확인하고, 맞으면 `extract`가 쓰도록 기억합니다.
    public var unlock: @Sendable (_ item: VaultBrowserItem, _ password: String) async throws -> Bool
    /// 압축을 풀어 업로드 큐에 넣고, 올리기 시작한 파일 수를 돌려줍니다.
    public var extract: @Sendable (
        _ request: ArchiveExtractRequest,
        _ progress: @escaping ProgressHandler
    ) async throws -> Int
    /// 받아 둔 압축 파일을 지웁니다.
    public var close: @Sendable () async -> Void

    public init(
        maxExpandedBytes: Int64,
        loadEntries: @escaping @Sendable (
            VaultBrowserItem, ArchiveNameEncoding, @escaping ProgressHandler
        ) async throws -> [ArchiveEntrySummary],
        passwordVault: ArchivePasswordVault,
        unlock: @escaping @Sendable (VaultBrowserItem, String) async throws -> Bool,
        extract: @escaping @Sendable (ArchiveExtractRequest, @escaping ProgressHandler) async throws -> Int,
        close: @escaping @Sendable () async -> Void
    ) {
        self.maxExpandedBytes = maxExpandedBytes
        self.loadEntries = loadEntries
        self.passwordVault = passwordVault
        self.unlock = unlock
        self.extract = extract
        self.close = close
    }
}

/// 압축 풀기 요청입니다.
public struct ArchiveExtractRequest: Equatable, Sendable {
    public var item: VaultBrowserItem
    public var encoding: ArchiveNameEncoding
    public var wrapMode: ArchiveWrapMode
}

/// 화면에 그대로 보여 줄 문구가 정해진 오류입니다. 로그에는 남기지 마세요.
public struct ArchiveExtractUserError: LocalizedError, Equatable {
    public var message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// 압축 풀기 진행 보고입니다.
public struct ArchiveExtractProgress: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case receiving
        case reading
        case checkingPassword
        case extracting
        case creatingFolders

        public var koreanTitle: String {
            switch self {
            case .receiving: "압축 파일을 받는 중이에요…"
            case .reading: "압축 파일 내용을 읽는 중이에요…"
            case .checkingPassword: "비밀번호를 확인하는 중이에요…"
            case .extracting: "압축을 푸는 중이에요…"
            case .creatingFolders: "보관함에 폴더를 만드는 중이에요…"
            }
        }
    }

    public var step: Step
    /// 이 단계의 진행률(0...1)입니다. 알 수 없으면 `nil`입니다.
    public var fraction: Double?

    public init(step: Step, fraction: Double? = nil) {
        self.step = step
        self.fraction = fraction.map { min(1, max(0, $0)) }
    }
}

/// 폴더 감싸기 선택지입니다.
public enum ArchiveFolderChoice: String, CaseIterable, Identifiable, Sendable {
    /// 맨 위가 폴더 하나가 아니면 압축 파일 이름의 폴더를 만듭니다.
    case automatic
    case customName
    case direct

    public var id: String { rawValue }

    public var koreanTitle: String {
        switch self {
        case .automatic: "자동"
        case .customName: "직접 이름 지정"
        case .direct: "바로 풀기"
        }
    }
}

/// 압축 풀기 화면 뷰 모델입니다. SwiftUI를 import하지 않습니다.
///
/// 안전하지 않은 경로, 이름 충돌, 크기 한도는 실제로 풀 때와 같은
/// `ArchiveExtractPlanner`로 미리 확인합니다.
@MainActor
@Observable
public final class ArchiveExtractViewModel {
    public let item: VaultBrowserItem
    public private(set) var entries: [ArchiveEntrySummary] = []
    /// 풀 수 있으면 계획이, 없으면 `issue`가 있습니다.
    public private(set) var plan: ArchiveExtractPlan?
    /// 시작할 수 없는 이유입니다.
    public private(set) var issue: String?
    public private(set) var isLoading = false
    public private(set) var isExtracting = false
    public private(set) var progress: ArchiveExtractProgress?
    public private(set) var errorMessage: String?
    /// 올리기 시작한 파일 수입니다. 끝나기 전에는 `nil`입니다.
    public private(set) var startedFileCount: Int?
    /// 저장한 비밀번호로 열었는지 여부입니다.
    public private(set) var openedWithSavedPassword = false
    /// 비밀번호가 틀렸거나 저장하지 못했을 때의 안내입니다.
    public private(set) var passwordIssue: String?

    public var password = ""
    public var savesPassword = false
    /// 저장할 비밀번호의 이름입니다.
    public var passwordName = ""

    public var encoding: ArchiveNameEncoding = .auto
    public var folderChoice: ArchiveFolderChoice = .automatic {
        didSet { updatePlan() }
    }

    public var customFolderName = "" {
        didSet { updatePlan() }
    }

    @ObservationIgnored
    private let actions: ArchiveExtractActions
    @ObservationIgnored
    private var extractTask: Task<Void, Never>?
    private var isUnlocked = false
    @ObservationIgnored
    private var hasTriedSavedPasswords = false

    public init(item: VaultBrowserItem, actions: ArchiveExtractActions) {
        self.item = item
        self.actions = actions
    }

    public var canStart: Bool {
        plan != nil && !isLoading && !isExtracting && startedFileCount == nil
            && (!needsPassword || hasPasswordInput)
    }

    /// 비밀번호를 입력받아야 풀 수 있는지 여부입니다.
    public var needsPassword: Bool {
        !isUnlocked && !isLoading && entries.contains(where: \.needsPassword)
    }

    private var hasPasswordInput: Bool {
        !password.isEmpty
            && (!savesPassword || !passwordName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// 고른 인코딩으로 항목 목록을 읽습니다.
    public func loadEntries() async {
        guard !isLoading, !isExtracting else { return }
        isLoading = true
        issue = nil
        plan = nil
        defer {
            isLoading = false
            progress = nil
        }
        do {
            entries = try await actions.loadEntries(item, encoding) { [weak self] update in
                self?.progress = update
            }
            updatePlan()
            if plan != nil {
                try await trySavedPasswords()
            }
        } catch {
            entries = []
            plan = nil
            if !Self.isCancellation(error) {
                issue = Self.message(for: error)
            }
        }
    }

    /// 압축 풀기를 시작합니다.
    public func start() {
        guard canStart else { return }
        isExtracting = true
        errorMessage = nil
        passwordIssue = nil
        let request = ArchiveExtractRequest(item: item, encoding: encoding, wrapMode: wrapMode)
        extractTask = Task { await run(request) }
    }

    /// 푸는 중이면 멈춥니다. 풀어 둔 사본은 액션이 지웁니다.
    public func cancel() {
        extractTask?.cancel()
    }

    /// 화면을 닫을 때 부릅니다. 하던 일을 멈추고 받아 둔 파일을 지웁니다.
    public func close() {
        cancel()
        password = ""
        let close = actions.close
        Task { await close() }
    }

    /// 실행이 끝날 때까지 기다립니다(테스트용).
    public func waitUntilFinished() async {
        await extractTask?.value
    }

    public func dismissError() {
        errorMessage = nil
    }

    private var wrapMode: ArchiveWrapMode {
        switch folderChoice {
        case .automatic: .auto
        case .customName: .custom(customFolderName)
        case .direct: .none
        }
    }

    /// 저장한 비밀번호를 최근에 쓴 순서로 한 번만 시도합니다.
    private func trySavedPasswords() async throws {
        guard !isUnlocked, !hasTriedSavedPasswords, entries.contains(where: \.needsPassword) else { return }
        progress = ArchiveExtractProgress(step: .checkingPassword)
        let vault = actions.passwordVault
        let unlock = actions.unlock
        let item = item
        do {
            openedWithSavedPassword = try await vault.trySavedPasswords { try await unlock(item, $0) } != nil
            isUnlocked = openedWithSavedPassword
            if isUnlocked {
                try await reloadUnlockedEntries()
            }
        } catch is ArchivePasswordVaultError {
            // 저장한 목록을 못 읽어도 직접 입력해서 풀 수 있습니다.
        }
        hasTriedSavedPasswords = true
        if !isUnlocked {
            passwordName = await MoveConflictPlanner.uniqueName(
                for: String((item.name as NSString).deletingPathExtension.prefix(50)),
                existingNames: (try? vault.list()) ?? []
            )
        }
    }

    /// 이름까지 잠긴 압축은 비밀번호를 안 뒤에야 진짜 목록을 읽을 수 있습니다.
    private func reloadUnlockedEntries() async throws {
        entries = try await actions.loadEntries(item, encoding) { _ in }
        updatePlan()
    }

    /// 입력한 비밀번호를 확인합니다. 저장하지 못해도 푸는 일은 계속합니다.
    private func unlockWithInput() async throws -> Bool {
        progress = ArchiveExtractProgress(step: .checkingPassword)
        guard try await actions.unlock(item, password) else {
            passwordIssue = "비밀번호가 맞지 않아요. 다시 입력해 주세요. 맞는 비밀번호인데도 안 되면 압축 파일이 손상된 것일 수 있어요."
            return false
        }
        isUnlocked = true
        if savesPassword {
            do {
                try await actions.passwordVault.add(label: passwordName, password: password)
            } catch {
                passwordIssue = "비밀번호는 맞지만 저장하지 못했어요. \(Self.message(for: error))"
            }
        }
        password = ""
        return true
    }

    private func run(_ request: ArchiveExtractRequest) async {
        defer {
            isExtracting = false
            progress = nil
            extractTask = nil
        }
        do {
            if needsPassword {
                guard try await unlockWithInput() else { return }
                try await reloadUnlockedEntries()
                guard plan != nil else { return }
            }
            startedFileCount = try await actions.extract(request) { [weak self] update in
                self?.progress = update
            }
        } catch {
            if !Self.isCancellation(error) {
                errorMessage = Self.message(for: error)
            }
        }
    }

    private func updatePlan() {
        plan = nil
        // 목록을 읽지 못했으면 그 이유를 그대로 둡니다.
        guard !entries.isEmpty || issue == nil else { return }
        issue = nil
        do {
            plan = try ArchiveExtractPlanner.plan(
                archiveName: item.name,
                entries: entries,
                options: ArchiveExtractOptions(
                    wrapMode: wrapMode,
                    maxExpandedBytes: actions.maxExpandedBytes
                )
            )
        } catch {
            issue = Self.message(for: error)
        }
    }

    /// 취소로 끊긴 네트워크 요청은 다른 오류로 올 수 있어 작업 상태도 함께 봅니다.
    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || Task.isCancelled
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription
            ?? "압축을 풀지 못했어요. 연결을 확인하고 다시 시도해 주세요."
    }
}
