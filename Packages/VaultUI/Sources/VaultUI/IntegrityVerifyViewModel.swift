import Foundation
import Observation
import VaultCore

/// 무결성 검사가 실제 보관함과 닿는 지점입니다. 둘 다 읽기만 합니다.
public struct IntegrityVerifyActions: Sendable {
    /// 고른 항목 안의 파일을 찾습니다. `found`로 지금까지 찾은 파일 수를 알립니다.
    public var list: @Sendable (
        _ item: VaultBrowserItem,
        _ found: @escaping @Sendable (Int) async -> Void
    ) async throws -> IntegrityVerifyListing
    /// 파일들을 검사합니다. 취소하면 그때까지 확인한 결과만 돌려줍니다.
    public var run: @Sendable (
        _ level: IntegrityVerifyLevel,
        _ files: [IntegrityVerifyFile],
        _ progress: @escaping IntegrityVerifier.Progress
    ) async throws -> [IntegrityVerifyResult]

    public init(
        list: @escaping @Sendable (
            VaultBrowserItem,
            @escaping @Sendable (Int) async -> Void
        ) async throws -> IntegrityVerifyListing,
        run: @escaping @Sendable (
            IntegrityVerifyLevel,
            [IntegrityVerifyFile],
            @escaping IntegrityVerifier.Progress
        ) async throws -> [IntegrityVerifyResult]
    ) {
        self.list = list
        self.run = run
    }
}

/// 무결성 검사 화면 뷰 모델입니다. 화면을 닫아도 검사가 이어지도록 탐색기 뷰 모델이 들고 있습니다.
@MainActor
@Observable
public final class IntegrityVerifyViewModel {
    public enum RunState: Equatable, Sendable {
        case idle
        /// 폴더 안의 파일을 찾는 중입니다.
        case listing
        /// 내려받을 양을 보여 주고 시작할지 묻는 중입니다.
        case confirming
        case running
        case completed
        case cancelled
        case failed
    }

    /// 결과 목록 필터입니다.
    public enum ResultFilter: String, CaseIterable, Identifiable, Sendable {
        case all
        case problems
        case ok

        public var id: String { rawValue }

        public var koreanTitle: String {
            switch self {
            case .all: "전체"
            case .problems: "문제만"
            case .ok: "이상 없음"
            }
        }
    }

    public var level: IntegrityVerifyLevel = .quick
    public var resultFilter: ResultFilter = .all
    /// 검사할 폴더나 파일입니다. 사용자가 고르기 전에는 `nil`입니다.
    public private(set) var target: VaultBrowserItem?
    public private(set) var state: RunState = .idle
    public private(set) var listing = IntegrityVerifyListing()
    public private(set) var foundCount = 0
    public private(set) var checkedCount = 0
    public private(set) var receivedBytes: Int64 = 0
    /// 내려받을 최대 바이트 수입니다.
    public private(set) var totalBytes: Int64 = 0
    public private(set) var results: [IntegrityVerifyResult] = []
    /// 결과를 만든 검사 수준입니다. 수준을 바꿔도 결과 설명이 달라지지 않게 따로 둡니다.
    public private(set) var lastRunLevel: IntegrityVerifyLevel?
    public private(set) var errorMessage: String?

    @ObservationIgnored
    private let actions: IntegrityVerifyActions
    @ObservationIgnored
    private var runningTask: Task<Void, Never>?
    /// 로그아웃 뒤 늦게 끝난 검사가 이전 계정의 결과를 되살리지 않게 합니다.
    @ObservationIgnored
    private var runID = 0

    public init(actions: IntegrityVerifyActions) {
        self.actions = actions
    }

    deinit {
        runningTask?.cancel()
    }

    public var isBusy: Bool { [.listing, .confirming, .running].contains(state) }
    public var canStart: Bool { target != nil && !isBusy }

    public var progress: Double {
        if totalBytes > 0 {
            return min(1, Double(receivedBytes) / Double(totalBytes))
        }
        return listing.files.isEmpty ? 0 : min(1, Double(checkedCount) / Double(listing.files.count))
    }

    public func count(_ status: IntegrityVerifyStatus) -> Int {
        results.count { $0.status == status }
    }

    public var filteredResults: [IntegrityVerifyResult] {
        switch resultFilter {
        case .all: results
        case .problems: results.filter { $0.status != .ok }
        case .ok: results.filter { $0.status == .ok }
        }
    }

    /// 검사할 항목을 고릅니다. 이미 검사 중이면 그 검사를 그대로 둡니다.
    public func select(_ item: VaultBrowserItem) {
        guard !isBusy, item.id != target?.id else { return }
        reset()
        target = item
    }

    /// 파일 목록을 확인합니다. 내려받을 것이 있으면 바로 시작하지 않고 `confirm()`을 기다립니다.
    public func start() {
        guard canStart, let target else { return }
        clearRun()
        state = .listing
        let id = runID
        let level = level
        runningTask = Task(priority: .utility) { [weak self, actions] in
            do {
                let listing = try await actions.list(target) { [weak self] count in
                    await self?.noteFound(count, id: id)
                }
                try Task.checkCancellation()
                self?.finishListing(listing, level: level, id: id)
            } catch {
                self?.fail(error, id: id)
            }
        }
    }

    private func finishListing(_ listing: IntegrityVerifyListing, level: IntegrityVerifyLevel, id: Int) {
        guard id == runID else { return }
        self.listing = listing
        foundCount = listing.files.count
        totalBytes = listing.downloadBytes(level: level)
        state = .confirming
        if totalBytes == 0 {
            confirm()
        }
    }

    /// 내려받을 양을 확인한 뒤 검사를 시작합니다.
    public func confirm() {
        guard state == .confirming else { return }
        state = .running
        let id = runID
        let level = level
        let files = listing.files
        runningTask = Task(priority: .utility) { [weak self, actions] in
            do {
                let results = try await actions.run(level, files) { [weak self] files, bytes in
                    await self?.noteProgress(files: files, bytes: bytes, id: id)
                }
                self?.finish(results, level: level, id: id)
            } catch {
                self?.fail(error, id: id)
            }
        }
    }

    private func finish(_ results: [IntegrityVerifyResult], level: IntegrityVerifyLevel, id: Int) {
        guard id == runID else { return }
        self.results = results
        lastRunLevel = level
        state = results.count < listing.files.count ? .cancelled : .completed
    }

    private func fail(_ error: any Error, id: Int) {
        guard id == runID else { return }
        guard !Task.isCancelled, !(error is CancellationError) else {
            state = .cancelled
            return
        }
        state = .failed
        errorMessage = (error as? any LocalizedError)?.errorDescription
            ?? "검사를 시작하지 못했어요. 연결을 확인하고 다시 시도해 주세요."
    }

    private func noteFound(_ count: Int, id: Int) {
        guard id == runID else { return }
        foundCount = count
    }

    private func noteProgress(files: Int, bytes: Int64, id: Int) {
        guard id == runID else { return }
        checkedCount += files
        receivedBytes += bytes
    }

    /// 검사를 멈춥니다. 그때까지 확인한 결과는 보여 줍니다.
    public func cancel() {
        if state == .confirming {
            state = .cancelled
        } else {
            runningTask?.cancel()
        }
    }

    /// 로그아웃할 때 검사를 멈추고 이전 계정의 파일 이름을 모두 지웁니다.
    public func reset() {
        runningTask?.cancel()
        clearRun()
        target = nil
        state = .idle
    }

    private func clearRun() {
        runID += 1
        listing = IntegrityVerifyListing()
        foundCount = 0
        checkedCount = 0
        receivedBytes = 0
        totalBytes = 0
        results = []
        lastRunLevel = nil
        errorMessage = nil
    }

    /// 지금 하는 일이 끝날 때까지 기다립니다(테스트용).
    public func waitUntilFinished() async {
        // 크기 검사는 목록을 확인한 작업이 검사 작업을 이어서 만듭니다.
        while state == .listing || state == .running {
            await runningTask?.value
        }
    }

    public func dismissError() {
        errorMessage = nil
    }

    /// 전체 목록 내보내기 텍스트입니다. Drive 식별자는 담지 않습니다.
    public func exportText(now: Date = Date()) -> String {
        let level = lastRunLevel ?? level
        var lines = [
            "CloudVault 무결성 검사 결과",
            "검사한 위치: \(target?.path ?? "")",
            "검사 수준: \(level.koreanTitle)",
            level.koreanCoverage,
            "생성 시각: \(now.formatted(date: .abbreviated, time: .shortened))",
            IntegrityVerifyStatus.allCases.map { "\($0.koreanTitle) \(count($0))개" }.joined(separator: " · "),
        ]
        if results.count < listing.files.count {
            lines.append("도중에 취소해 \(listing.files.count)개 중 \(results.count)개만 확인했어요.")
        }
        if listing.unreadableNameCount > 0 {
            lines.append("이름을 풀지 못해 검사하지 못한 항목 \(listing.unreadableNameCount)개")
        }
        lines.append("")
        lines += results.map { result in
            "[\(result.status.koreanTitle)] \(result.path)" + (result.detail.map { " — \($0)" } ?? "")
        }
        return lines.joined(separator: "\n")
    }
}
