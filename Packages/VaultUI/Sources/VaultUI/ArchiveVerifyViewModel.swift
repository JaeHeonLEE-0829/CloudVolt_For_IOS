import Foundation
import Observation

/// 무결성 검증 화면이 바깥 세상과 닿는
/// 지점을 클로저로 주입받는 구조입니다.
///
/// 코어(검증) API가 병렬 구현 중이라, 이 파일은 UI 자체
/// 모델만으로 독립 동작합니다. 코디네이터가 실제 엔진을 어댑터로 연결할 때
/// 이 클로저들을 채워 넣으면 됩니다. 기본값은 목 동작(`ArchiveVerifyMock`)
/// 이라 실제 계정 없이도 화면 흐름을 확인할 수 있습니다.
///
/// 진행 콜백은 `@MainActor`라 어댑터가 어느 큐에서든 `await`로 호출하면 됩니다.
public struct ArchiveVerifyActions: Sendable {
    /// 무결성 검증을 실행하고 항목별 결과를 돌려줍니다.
    public var runVerification: @Sendable (
        _ level: IntegrityVerifyLevel,
        _ progress: @escaping @MainActor @Sendable (IntegrityVerifyProgress) -> Void
    ) async throws -> [IntegrityResultEntry]

    public init(
        runVerification: @escaping @Sendable (
            IntegrityVerifyLevel,
            @escaping @MainActor @Sendable (IntegrityVerifyProgress) -> Void
        ) async throws -> [IntegrityResultEntry] = { _, _ in [] }
    ) {
        self.runVerification = runVerification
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
    let actions: ArchiveVerifyActions
    @ObservationIgnored
    private var runningTask: Task<Void, Never>?

    public init(actions: ArchiveVerifyActions = .mock) {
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
