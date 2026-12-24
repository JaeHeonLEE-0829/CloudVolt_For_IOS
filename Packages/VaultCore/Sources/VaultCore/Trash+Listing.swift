import DriveClient
import Foundation
import VaultCrypto

public extension VaultTrashEngine {
    /// 휴지통 목록을 복호화해 돌려줍니다. 최신순이고, 읽는 동안 `onPartial`로 지금까지의 목록을 줍니다.
    ///
    /// Drive 휴지통 목록은 계정 전체를 담으므로, 부모 체인이 보관함
    /// 루트로 이어지는 항목만 남깁니다. 체인을 확인할 수 없는 항목은
    /// 보관함 밖으로 보고 제외합니다(보관함 밖 파일을 보여 주거나
    /// 지우는 쪽이 더 위험합니다). 폴더째 지운 것의 안쪽 항목도 뺍니다.
    ///
    /// 일부를 읽지 못하면 읽은 만큼 `isComplete` 없이 돌려주고, 하나도 없으면 오류를 던집니다.
    func loadListing(
        onPartial: @Sendable (VaultTrashListing) async -> Void = { _ in }
    ) async throws -> VaultTrashListing {
        let (listing, failure) = try await readListing(onPartial: onPartial)
        if let failure, listing.items.isEmpty {
            throw failure
        }
        return listing
    }
}

extension VaultTrashEngine {
    /// 목록과, 읽지 못한 부분이 있으면 그 이유를 돌려줍니다.
    func readListing(
        onPartial: @Sendable (VaultTrashListing) async -> Void
    ) async throws -> (listing: VaultTrashListing, failure: (any Error)?) {
        let ancestors = TrashAncestors(service: service)
        return try await withThrowingTaskGroup(of: TrashListingRun.Response.self) { group in
            var run = TrashListingRun(crypt: crypt, vaultRootID: vaultRootID, maximumDepth: maximumDepth)
            var lastShown: ContinuousClock.Instant?
            while true {
                while let request = run.nextRequest() {
                    group.addTask { await respond(to: request, ancestors: ancestors) }
                }
                guard let response = try await group.next() else {
                    break
                }
                try Task.checkCancellation()
                run.receive(response)
                while case let ids = run.takeUnknownFolderIDs(), !ids.isEmpty {
                    await run.learn(indexed: indexedFolders(ids), asked: ids)
                }
                // 화면을 너무 자주 바꾸지 않게 0.5초에 한 번만 알립니다.
                if lastShown.map({ $0.duration(to: .now) >= .milliseconds(500) }) ?? true {
                    await onPartial(run.listing(isComplete: false))
                    lastShown = .now
                }
            }
            return (run.listing(isComplete: run.failure == nil), run.failure)
        }
    }

    private func respond(
        to request: TrashListingRun.Request,
        ancestors: TrashAncestors
    ) async -> TrashListingRun.Response {
        do {
            switch request {
            case let .page(slice, token):
                return try await .page(slice, isFirst: token == nil, service.trashPage(of: slice, pageToken: token))
            case let .folder(id):
                return try await .folder(id, ancestors.folder(id: id))
            }
        } catch {
            return .failed(request, error)
        }
    }
}

/// 휴지통을 한 번 읽는 동안의 상태입니다. 무엇을 요청할지 정하고 받은 것을 목록으로 만듭니다.
struct TrashListingRun {
    enum Request: Sendable {
        case page(DriveListSlice, token: String?)
        case folder(String)
    }

    enum Response: Sendable {
        case page(DriveListSlice, isFirst: Bool, DriveFileListResponse)
        case folder(String, DriveFile?)
        case failed(Request, any Error)
    }

    static let maximumConcurrentPages = 4
    static let maximumConcurrentLookups = 6
    /// 조각을 이보다 많이 벌여 놓지 않습니다. 나눌 때마다 한 페이지쯤 다시 읽습니다.
    static let maximumSlices = 64
    /// 모르는 폴더가 이보다 많으면 하나씩 묻지 않고 살아 있는 폴더 목록을 읽습니다.
    static let maximumSingleLookups = 150

    private(set) var failure: (any Error)?

    private let crypt: VaultCrypt
    private let vaultRootID: String
    private let maximumDepth: Int
    private var pages: [(slice: DriveListSlice, token: String?)] = [
        (DriveListSlice(.trashedFolders), nil), (DriveListSlice(.trashedFiles), nil),
    ]
    private var runningPages: [DriveListSlice.Kind: Int] = [:]
    private var lookups: [String] = []
    private var runningLookups = 0
    private var hasReadLiveFolders = false
    /// 휴지통의 폴더를 다 읽기 전에는 함께 지워진 항목인지 확신할 수 없습니다.
    private var knowsTrashedFolders = false

    private var folders: [String: DriveFile] = [:]
    private var folderNames: [String: String] = [:]
    private var missingFolderIDs: Set<String> = []
    private var askedFolderIDs: Set<String> = []
    /// 상위 폴더를 아직 몰라 기다리는 항목입니다. 키는 기다리는 폴더입니다.
    private var waiting: [String: [DriveFile]] = [:]
    private var seenIDs: Set<String> = []
    private var items: [VaultTrashItem] = []
    private var undecryptableCount = 0
    private var needsSort = false

    init(crypt: VaultCrypt, vaultRootID: String, maximumDepth: Int) {
        self.crypt = crypt
        self.vaultRootID = vaultRootID
        self.maximumDepth = maximumDepth
    }

    mutating func listing(isComplete: Bool) -> VaultTrashListing {
        if needsSort {
            items.sort(by: Self.isNewer)
            needsSort = false
        }
        return VaultTrashListing(
            items: items,
            undecryptableCount: undecryptableCount,
            readCount: seenIDs.count,
            isComplete: isComplete
        )
    }

    /// Drive는 내 드라이브 항목의 삭제 시각을 주지 않아, 없으면 수정 시각으로 견줍니다.
    private static func isNewer(_ lhs: VaultTrashItem, _ rhs: VaultTrashItem) -> Bool {
        let left = lhs.trashedAt ?? lhs.modifiedAt ?? .distantPast
        let right = rhs.trashedAt ?? rhs.modifiedAt ?? .distantPast
        return left == right ? lhs.id < rhs.id : left > right
    }
}

// MARK: - 요청

extension TrashListingRun {
    /// 지금 보낼 수 있는 요청입니다. 없으면 `nil`입니다.
    mutating func nextRequest() -> Request? {
        if knowsTrashedFolders, !hasReadLiveFolders, lookups.count > Self.maximumSingleLookups {
            lookups.removeAll { waiting[$0] == nil }
            if lookups.count > Self.maximumSingleLookups {
                hasReadLiveFolders = true
                pages.append((DriveListSlice(.liveFolders), nil))
            }
        }
        let nextPage = pages.indices.min { pages[$0].slice.kind.rawValue < pages[$1].slice.kind.rawValue }
        if runningPages.values.reduce(0, +) < Self.maximumConcurrentPages, let index = nextPage {
            let page = pages.remove(at: index)
            runningPages[page.slice.kind, default: 0] += 1
            return .page(page.slice, token: page.token)
        }
        guard knowsTrashedFolders, !isReading(.liveFolders), runningLookups < Self.maximumConcurrentLookups else {
            return nil
        }
        while let id = lookups.popLast() {
            // 기다리는 사이 폴더 목록에서 찾았으면 묻지 않습니다.
            if waiting[id] != nil {
                runningLookups += 1
                return .folder(id)
            }
        }
        return nil
    }

    private func isReading(_ kind: DriveListSlice.Kind) -> Bool {
        runningPages[kind, default: 0] > 0 || pages.contains { $0.slice.kind == kind }
    }

    mutating func receive(_ response: Response) {
        switch response {
        case let .page(slice, isFirst, page):
            runningPages[slice.kind, default: 0] -= 1
            queueNextPage(of: slice, isFirst: isFirst, token: page.nextPageToken)
            add(page.files, kind: slice.kind)
        case let .folder(id, folder):
            runningLookups -= 1
            if let folder {
                folders[id] = folder
            } else {
                missingFolderIDs.insert(id)
            }
            release(id)
        case let .failed(request, error):
            fail(request, error)
        }
        if !knowsTrashedFolders, !isReading(.trashedFolders) {
            knowsTrashedFolders = true
            for id in Array(waiting.keys) {
                release(id)
            }
        }
    }

    private mutating func queueNextPage(of slice: DriveListSlice, isFirst: Bool, token: String?) {
        guard let token, !token.isEmpty, failure.map(VaultTrashEngine.stopsEverything) != true else {
            return
        }
        let openSlices = pages.count + runningPages.values.reduce(0, +)
        let parts = isFirst && openSlices < Self.maximumSlices ? slice.split() : []
        if parts.count > 1 {
            pages += parts.map { ($0, nil) }
        } else {
            pages.insert((slice, token), at: 0)
        }
    }

    /// 한 부분이 실패해도 나머지는 읽습니다. 요청이 막혔거나 연결이 없으면 새 요청을 보내지 않습니다.
    private mutating func fail(_ request: Request, _ error: any Error) {
        switch request {
        case let .page(slice, _):
            runningPages[slice.kind, default: 0] -= 1
        case let .folder(id):
            runningLookups -= 1
            waiting[id] = nil
        }
        if VaultTrashEngine.stopsEverything(error) {
            failure = error
            pages = []
            lookups = []
        } else {
            failure = failure ?? error
        }
    }
}

// MARK: - 폴더 찾기와 분류

extension TrashListingRun {
    /// 아직 아무 데도 묻지 않은 상위 폴더입니다.
    mutating func takeUnknownFolderIDs() -> [String] {
        waiting.keys.filter { folders[$0] == nil && askedFolderIDs.insert($0).inserted }
    }

    /// 색인에서 찾은 폴더를 넣고, 못 찾은 폴더는 Drive에 물을 목록에 넣습니다.
    mutating func learn(indexed found: [VaultBrowserItem], asked: [String]) {
        for item in found where item.isDirectory && folders[item.id] == nil {
            guard let parentID = item.parentID else {
                continue
            }
            folders[item.id] = DriveFile(
                id: item.id,
                name: "",
                mimeType: DriveFile.folderMimeType,
                parents: [parentID]
            )
            folderNames[item.id] = item.name
        }
        for id in asked where folders[id] != nil {
            release(id)
        }
        if failure.map(VaultTrashEngine.stopsEverything) != true {
            lookups += asked.filter { folders[$0] == nil }
        }
    }

    private mutating func add(_ files: [DriveFile], kind: DriveListSlice.Kind) {
        if kind != .trashedFiles {
            // 휴지통 목록은 색인보다 새것이므로 덮어씁니다. 살아 있는 폴더는 모르던 것만 넣습니다.
            for folder in files where kind == .trashedFolders || folders[folder.id] == nil {
                folders[folder.id] = folder
                folderNames[folder.id] = nil
            }
            for folder in files {
                release(folder.id)
            }
        }
        if kind != .liveFolders {
            for file in files where seenIDs.insert(file.id).inserted {
                place(file)
            }
        }
    }

    /// 폴더를 기다리던 항목을 다시 분류합니다.
    private mutating func release(_ folderID: String) {
        for file in waiting.removeValue(forKey: folderID) ?? [] {
            place(file)
        }
    }

    private mutating func place(_ file: DriveFile) {
        if !file.explicitlyTrashed, let parentID = file.parents?.first, parentID != vaultRootID {
            if folders[parentID]?.trashed == true {
                // 폴더째 지운 것의 안쪽 항목이라 폴더만 보여 줍니다.
                return
            }
            if !knowsTrashedFolders {
                waiting[parentID, default: []].append(file)
                return
            }
        }
        var currentID = file.parents?.first
        var visited: Set<String> = []
        while let id = currentID, id != vaultRootID {
            guard !missingFolderIDs.contains(id), visited.count <= 500, visited.insert(id).inserted else {
                return
            }
            guard let folder = folders[id] else {
                waiting[id, default: []].append(file)
                return
            }
            currentID = folder.parents?.first
        }
        if currentID != nil {
            show(file)
        }
    }

    private mutating func show(_ file: DriveFile) {
        let decryptedName = try? crypt.decryptName(file.name)
        if decryptedName == nil {
            undecryptableCount += 1
        }
        let ancestry = resolveAncestry(of: file)
        items.append(
            VaultTrashItem(
                id: file.id,
                decryptedName: decryptedName,
                originalPath: decryptedName.flatMap { name in
                    ancestry.parentPath.map { VaultPath.appending(name, to: $0) }
                },
                isDirectory: file.isFolder,
                size: file.size ?? 0,
                trashedAt: file.trashedTime,
                modifiedAt: file.modifiedTime,
                parentID: file.parents?.first,
                encryptedName: file.name,
                depth: ancestry.depth,
                explicitlyTrashed: file.explicitlyTrashed
            )
        )
        needsSort = true
    }

    /// 부모 체인을 따라 원래 경로와 깊이를 구합니다. 이미 읽은 폴더만 씁니다.
    /// 이름을 풀 수 없는 폴더가 끼어 있으면 경로는 `nil`이고 깊이만 셉니다.
    private mutating func resolveAncestry(of file: DriveFile) -> (parentPath: String?, depth: Int) {
        var segments: [String]? = []
        var depth = 0
        var visited: Set<String> = [file.id]
        var parentID = file.parents?.first
        while let currentParentID = parentID {
            if currentParentID == vaultRootID {
                return (segments.map { VaultPath.normalized("/" + $0.reversed().joined(separator: "/")) }, depth)
            }
            guard depth < maximumDepth + 1,
                  !visited.contains(currentParentID),
                  let parent = folders[currentParentID]
            else {
                return (nil, depth + 1)
            }
            visited.insert(currentParentID)
            depth += 1
            if let name = folderNames[currentParentID] ?? (try? crypt.decryptName(parent.name)) {
                folderNames[currentParentID] = name
                segments?.append(name)
            } else {
                segments = nil
            }
            parentID = parent.parents?.first
        }
        return (nil, depth)
    }
}
