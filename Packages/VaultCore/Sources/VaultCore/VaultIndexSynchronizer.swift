import DriveClient
import Foundation

/// 색인을 채울 원본입니다. 실제 앱은 Drive에 연결합니다.
public protocol VaultIndexSource: Sendable {
    func rootFolderID() async throws -> String
    func startChangesToken() async throws -> String
    /// 폴더들의 직속 항목입니다.
    func contents(of folders: [NameIndexFolder]) async throws -> [VaultBrowserItem]
    func changes(after token: String) async throws -> VaultIndexChangePage
}

public struct VaultIndexChangePage: Equatable, Sendable {
    public var changes: [NameIndexRemoteChange]
    public var nextToken: String
    public var hasMore: Bool

    public init(changes: [NameIndexRemoteChange], nextToken: String, hasMore: Bool) {
        self.changes = changes
        self.nextToken = nextToken
        self.hasMore = hasMore
    }
}

/// 보관함 전체 이름을 처음 한 번만 모으고, 그 뒤에는 바뀐 것만 받습니다(이슈 #12, #25).
///
/// 예전에는 앱을 켤 때마다 전체를 다시 읽어, 항목이 70만 개쯤이면 한 시간 가까이
/// 걸리고 그동안 기기가 뜨거웠습니다.
public actor VaultIndexSynchronizer {
    /// 한 번에 읽고 저장하는 폴더 수입니다. 저장하는 동안 검색이 기다리므로 너무 키우지 않습니다.
    private static let foldersPerStep = 200

    private let index: VaultNameIndex
    private let makeSource: @Sendable () async throws -> any VaultIndexSource
    private var task: Task<Void, any Error>?

    /// 지금 색인을 맞추고 있는지입니다(진단 리포트용).
    public var isSyncing: Bool {
        task != nil
    }

    public init(
        index: VaultNameIndex,
        makeSource: @escaping @Sendable () async throws -> any VaultIndexSource
    ) {
        self.index = index
        self.makeSource = makeSource
    }

    /// 색인을 최신으로 맞춥니다. 이미 도는 작업이 있으면 그 작업을 함께 기다립니다.
    public func sync(rebuild: Bool = false) async throws {
        if rebuild {
            await stop()
        }
        if let task {
            return try await task.value
        }
        let index = index
        let makeSource = makeSource
        let newTask = Task(priority: .utility) {
            try await Self.run(index: index, source: makeSource(), rebuild: rebuild)
        }
        task = newTask
        defer {
            if task == newTask {
                task = nil
            }
        }
        try await newTask.value
    }

    /// 도는 작업을 멈춥니다. 모은 것은 남아 다음에 이어 만듭니다.
    public func stop() async {
        while let running = task {
            running.cancel()
            _ = await running.result
            if task == running {
                task = nil
            }
        }
    }

    private static func run(
        index: VaultNameIndex,
        source: any VaultIndexSource,
        rebuild: Bool
    ) async throws {
        let rootFolderID = try await source.rootFolderID()
        let canContinue = try await index.canContinue(rootFolderID: rootFolderID)
        if rebuild || !canContinue {
            try await index.beginBuild(rootFolderID: rootFolderID, changesToken: source.startChangesToken())
        }
        try await readPendingFolders(index: index, source: source)
        if await index.status != .ready {
            try await index.finishBuild()
        }
        do {
            try await applyChanges(index: index, source: source, rootFolderID: rootFolderID)
        } catch let error as DriveError where !rebuild && isExpiredToken(error) {
            return try await run(index: index, source: source, rebuild: true)
        }
        try await readPendingFolders(index: index, source: source)
    }

    private static func readPendingFolders(index: VaultNameIndex, source: any VaultIndexSource) async throws {
        while true {
            try Task.checkCancellation()
            let folders = try await index.pendingFolders(limit: foldersPerStep)
            guard !folders.isEmpty else {
                return
            }
            let items = try await source.contents(of: folders)
            try Task.checkCancellation()
            try await index.record(items, contentsOf: folders)
        }
    }

    private static func applyChanges(
        index: VaultNameIndex,
        source: any VaultIndexSource,
        rootFolderID: String
    ) async throws {
        while let token = await index.changesToken {
            try Task.checkCancellation()
            let page = try await source.changes(after: token)
            try Task.checkCancellation()
            try await index.applyRemoteChanges(
                page.changes,
                rootFolderID: rootFolderID,
                newChangesToken: page.nextToken
            )
            if !page.hasMore {
                return
            }
        }
    }

    /// 너무 오래된 토큰이면 Drive가 이 오류들을 돌려줍니다. 처음부터 다시 모읍니다.
    private static func isExpiredToken(_ error: DriveError) -> Bool {
        switch error {
        case .notFound, .unexpectedStatus(statusCode: 400), .unexpectedStatus(statusCode: 410):
            true
        default:
            false
        }
    }
}
