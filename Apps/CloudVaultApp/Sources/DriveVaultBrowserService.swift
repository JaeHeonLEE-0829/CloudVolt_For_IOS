// swiftlint:disable type_body_length function_body_length file_length
import DriveClient
import Foundation
import VaultCore
import VaultCrypto

/// 실제 Drive 보관함을 탐색기 작업 경계에 연결하는 서비스입니다.
///
/// 목록은 `DriveVaultListing`으로 재귀 조회해 캐시하고, 경로 기반
/// 연산(폴더 생성·이동·복사)은 캐시된 폴더 경로→Drive ID 매핑으로
/// 대상 폴더를 찾습니다. 캐시에 없으면 목록을 한 번 다시 불러온 뒤
/// 재시도합니다. 이름은 암호화해 보내며, 충돌 시 자동 덮어쓰기는
/// 하지 않습니다. 오류 메시지에 Drive 식별자·암호명을 넣지 않습니다.
actor DriveVaultBrowserService {
    private let makeClient: @Sendable () async throws -> DriveClient
    private let makeCrypt: @Sendable () async throws -> VaultCrypt

    private var cachedRootFolderID: String?
    private var cachedItems: [VaultBrowserItem] = []
    /// 폴더 경로별로 최근에 나열한 경량 사본 항목(숨김 이름)입니다.
    private var companionItemsByFolder: [String: [VaultBrowserItem]] = [:]
    /// 지금 낡은 사본을 정리 중인 폴더 경로입니다(한 폴더에 한 번만).
    private var companionSweeps: Set<String> = []
    /// 한 번의 이동 작업 동안 같은 폴더를 여러 번 나열하지 않도록 기억하는 목록입니다.
    private var moveListingCache: [String: [VaultBrowserItem]] = [:]

    init(
        makeClient: @escaping @Sendable () async throws -> DriveClient,
        makeCrypt: @escaping @Sendable () async throws -> VaultCrypt
    ) {
        self.makeClient = makeClient
        self.makeCrypt = makeCrypt
    }

    /// 로그아웃하거나 다른 계정으로 바꿀 때 기억한 폴더를 잊습니다.
    func reset() {
        cachedRootFolderID = nil
        cachedItems = []
        companionItemsByFolder = [:]
        companionSweeps = []
        moveListingCache = [:]
    }

    // MARK: - 목록

    /// 폴더 하나의 직속 항목만 불러옵니다.
    ///
    /// 결과는 경로→Drive ID 캐시에도 합쳐, 방금 연 폴더 안에서 폴더
    /// 생성·이동 대상을 찾을 수 있게 합니다.
    /// - Parameters:
    ///   - folderID: 폴더의 Drive ID입니다. 모르면 `nil`이며 경로로 찾습니다.
    ///   - path: 폴더의 평문 경로입니다.
    func loadFolderItems(
        folderID: String?,
        path: String
    ) async throws -> [VaultBrowserItem] {
        do {
            let resolvedID: String = if let folderID {
                folderID
            } else {
                try await self.folderID(forPath: path)
            }
            return try await loadDirectItems(folderID: resolvedID, path: path)
        } catch {
            AppActivityLog.logFailure(
                category: .browser,
                action: "폴더 하나 불러오기",
                error: error
            )
            throw error
        }
    }

    private func loadDirectItems(folderID: String, path: String) async throws -> [VaultBrowserItem] {
        let listing = try await DriveVaultListing(client: makeClient(), crypt: makeCrypt())
        let raw = try await listing.allDirectItems(folderID: folderID, path: path)
        // 경량 사본은 보관함 항목이 아니라 목록에 보여 주지 않습니다. 재생 화질·정리용으로만 기억합니다.
        let items = LiteCopyName.shownInVault(raw)
        companionItemsByFolder[path] = raw.filter { !$0.isDirectory && LiteCopyName.isCompanionName($0.name) }
        scheduleStaleSweep(path: path, raw: raw)
        let itemIDs = Set(items.map(\.id))
        cachedItems.removeAll { $0.parentID == folderID || itemIDs.contains($0.id) }
        cachedItems.append(contentsOf: items)
        return items
    }

    /// 원본 동영상과 같은 폴더에 있는 경량 사본 항목들입니다. 재생 화질 메뉴가 씁니다.
    ///
    /// 목록에 이미 나열해 둔 폴더면 그것을 쓰고, 아니면 그 폴더만 다시 나열합니다.
    /// 실패하면 빈 목록이며 재생은 원본으로 이어집니다.
    func companionItems(for source: VaultBrowserItem) async -> [VaultBrowserItem] {
        guard !source.isDirectory, !LiteCopyName.isCompanionName(source.name) else {
            return []
        }
        let folderPath = VaultPath.parent(of: source.path)
        if let cached = companionItemsByFolder[folderPath] {
            return cached
        }
        do {
            let folderID: String = if let parentID = source.parentID {
                parentID
            } else {
                try await folderID(forPath: folderPath)
            }
            let listing = try await DriveVaultListing(client: makeClient(), crypt: makeCrypt())
            let raw = try await listing.allDirectItems(folderID: folderID, path: folderPath)
            companionItemsByFolder[folderPath] = raw.filter { !$0.isDirectory && LiteCopyName.isCompanionName($0.name) }
            scheduleStaleSweep(path: folderPath, raw: raw)
            return companionItemsByFolder[folderPath] ?? []
        } catch {
            return []
        }
    }

    /// 휴지통 엔진입니다. 보관함 루트 ID가 필요해 목록을 먼저 확보합니다.
    func trashEngine() async throws -> VaultTrashEngine {
        let client = try await makeClient()
        let crypt = try await makeCrypt()
        let rootID: String
        if let cachedRootFolderID {
            rootID = cachedRootFolderID
        } else {
            rootID = try await DriveVaultListing(client: client, crypt: crypt)
                .rootFolderID()
            cachedRootFolderID = rootID
        }
        return VaultTrashEngine(
            service: DriveClientTrashService(client: client),
            crypt: crypt,
            vaultRootID: rootID
        )
    }

    // MARK: - 폴더 생성·이름 변경·휴지통

    func createFolder(name: String, parentPath: String) async throws -> VaultBrowserItem {
        let client = try await makeClient()
        let crypt = try await makeCrypt()
        let parentID = try await folderID(forPath: parentPath)
        let created = try await client.createFolder(
            name: crypt.encryptName(name.precomposedStringWithCanonicalMapping),
            parentID: parentID
        )
        let item = VaultBrowserItem(
            id: created.id,
            name: name,
            isDirectory: true,
            modifiedAt: created.modifiedTime,
            parentID: parentID,
            path: VaultPath.appending(name, to: parentPath)
        )
        cachedItems.append(item)
        return item
    }

    /// 압축 파일 안의 폴더 구조를 새로 만들고, 상대 경로별 Drive ID를 돌려줍니다.
    ///
    /// `paths`는 상위 폴더가 먼저 와야 합니다. 빈 문자열은 `parentID` 폴더입니다.
    /// 방금 만든 폴더는 목록 조회에 늦게 나올 수 있어 경로 대신 ID로 이어 만듭니다.
    func createFolders(
        _ paths: [String],
        parentID: String,
        parentPath: String,
        onCreated: @Sendable (Int) async -> Void
    ) async throws -> [String: String] {
        let client = try await makeClient()
        let crypt = try await makeCrypt()
        var folderIDs = ["": parentID]
        for (index, path) in paths.enumerated() {
            try Task.checkCancellation()
            let name = (path as NSString).lastPathComponent
            guard let folderID = folderIDs[(path as NSString).deletingLastPathComponent] else {
                throw AppServiceError.vaultFolderNotFound
            }
            let created = try await client.createFolder(
                name: crypt.encryptName(name.precomposedStringWithCanonicalMapping),
                parentID: folderID
            )
            folderIDs[path] = created.id
            cachedItems.append(VaultBrowserItem(
                id: created.id,
                name: name,
                isDirectory: true,
                modifiedAt: created.modifiedTime,
                parentID: folderID,
                path: VaultPath.normalized(parentPath + "/" + path)
            ))
            await onCreated(index + 1)
        }
        return folderIDs
    }

    func rename(item: VaultBrowserItem, newName: String) async throws -> VaultBrowserItem {
        let client = try await makeClient()
        let crypt = try await makeCrypt()
        let parentPath = VaultPath.parent(of: item.path)
        var siblings: [VaultBrowserItem] = []
        // swiftlint:disable opening_brace
        if !item.isDirectory, !LiteCopyName.isCompanionName(item.name),
           let parentID = try? await resolvedFolderID(for: item, folderPath: parentPath)
        {
            // swiftlint:enable opening_brace
            siblings = await rawFolderItems(folderID: parentID, path: parentPath) ?? []
        }
        let updated = try await client.rename(
            fileID: item.id,
            name: crypt.encryptName(newName.precomposedStringWithCanonicalMapping)
        )
        if !item.isDirectory {
            await renameCompanions(
                oldSourceName: item.name,
                newSourceName: newName,
                siblings: siblings,
                client: client,
                crypt: crypt
            )
        }
        companionItemsByFolder = [:]
        var renamed = item
        renamed.name = newName
        renamed.path = VaultPath.appending(newName, to: parentPath)
        renamed.modifiedAt = updated.modifiedTime ?? item.modifiedAt
        replaceCachedSubtreePaths(oldPath: item.path, newPath: renamed.path)
        if let index = cachedItems.firstIndex(where: { $0.id == item.id }) {
            cachedItems[index] = renamed
        }
        return renamed
    }

    func trash(items: [VaultBrowserItem]) async throws {
        let client = try await makeClient()
        var rawListingCache: [String: [VaultBrowserItem]] = [:]
        for item in items {
            // 원본을 지우기 전에 같은 폴더의 사본을 찾아 둡니다.
            // 폴더는 안의 사본과 함께 휴지통으로 가므로 파일만 찾습니다.
            var companions: [VaultBrowserItem] = []
            if !item.isDirectory, !LiteCopyName.isCompanionName(item.name) {
                let folderPath = VaultPath.parent(of: item.path)
                if let parentID = try? await resolvedFolderID(for: item, folderPath: folderPath) {
                    let raw: [VaultBrowserItem]
                    if let cached = rawListingCache[parentID] {
                        raw = cached
                    } else {
                        let loaded = await rawFolderItems(folderID: parentID, path: folderPath) ?? []
                        rawListingCache[parentID] = loaded
                        raw = loaded
                    }
                    let names = Set(LiteCopyName.companionNamesOfSource(sourceName: item.name, in: raw))
                    companions = raw.filter { !$0.isDirectory && names.contains($0.name) }
                }
            }
            _ = try await client.trash(fileID: item.id)
            // 사본 정리 실패는 본 삭제를 막지 않습니다.
            for companion in companions {
                do {
                    _ = try await client.trash(fileID: companion.id)
                } catch {
                    AppActivityLog.logFailure(category: .browser, action: "경량 사본 정리(원본 삭제)", error: error)
                }
            }
        }
        companionItemsByFolder = [:]
        let ids = Set(items.map(\.id))
        let paths = items.map(\.path)
        cachedItems.removeAll { cached in
            ids.contains(cached.id)
                || paths.contains { cached.path.hasPrefix($0 + "/") }
        }
    }

    /// 원본이 바뀐 이름에 맞춰 같은 폴더의 경량 사본 이름도 바꿉니다.
    private func renameCompanions(
        oldSourceName: String,
        newSourceName: String,
        siblings: [VaultBrowserItem],
        client: DriveClient,
        crypt: VaultCrypt
    ) async {
        let pairs = LiteCopyName.renameCompanionPairs(
            oldSourceName: oldSourceName,
            newSourceName: newSourceName,
            in: siblings
        )
        let byName = Dictionary(siblings.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for pair in pairs where pair.fromName != pair.toName {
            guard let companion = byName[pair.fromName] else {
                continue
            }
            do {
                _ = try await client.rename(
                    fileID: companion.id,
                    name: crypt.encryptName(pair.toName.precomposedStringWithCanonicalMapping)
                )
            } catch {
                AppActivityLog.logFailure(category: .browser, action: "경량 사본 이름 바꾸기", error: error)
            }
        }
    }

    // MARK: - 이동·복사

    func move(
        items: [VaultBrowserItem],
        destinationPath: String,
        policy: MoveConflictPolicy
    ) async throws {
        let client = try await makeClient()
        let crypt = try await makeCrypt()
        moveListingCache = [:]
        for item in items {
            try await moveOne(
                item: item,
                destinationPath: destinationPath,
                policy: policy,
                client: client,
                crypt: crypt
            )
        }
        // 이동 결과(최종 이름·경로)는 다음 목록 새로고침으로 확정합니다.
        cachedItems = []
        companionItemsByFolder = [:]
        moveListingCache = [:]
    }

    func copy(
        items: [VaultBrowserItem],
        destinationPath: String,
        policy: MoveConflictPolicy
    ) async throws {
        let client = try await makeClient()
        let crypt = try await makeCrypt()
        for item in items {
            try await copyOne(
                item: item,
                destinationPath: destinationPath,
                policy: policy,
                client: client,
                crypt: crypt
            )
        }
        cachedItems = []
        companionItemsByFolder = [:]
    }

    private func moveOne(
        item: VaultBrowserItem,
        destinationPath: String,
        policy: MoveConflictPolicy,
        client: DriveClient,
        crypt: VaultCrypt
    ) async throws {
        let destinationID = try await folderID(forPath: destinationPath)
        let siblings = try await siblingItems(
            folderID: destinationID,
            destinationPath: destinationPath,
            client: client,
            crypt: crypt
        )
        let conflict = siblings.first {
            $0.id != item.id
                && VaultNameValidator.nameKey($0.name) == VaultNameValidator.nameKey(item.name)
        }
        if let conflict, item.isDirectory, conflict.isDirectory, policy == .merge {
            // 폴더 병합: 하위 항목을 대상 폴더로 옮긴 뒤 빈 원본
            // 폴더를 휴지통으로 보냅니다. 경량 사본은 원본을 옮길 때 함께 옮겨지므로
            // 여기서는 일반 항목만 돕니다.
            let targetPath = VaultPath.appending(conflict.name, to: destinationPath)
            for child in try await childItems(
                of: item,
                client: client,
                crypt: crypt
            ) where !LiteCopyName.isCompanionName(child.name) {
                try await moveOne(
                    item: child,
                    destinationPath: targetPath,
                    policy: .merge,
                    client: client,
                    crypt: crypt
                )
            }
            _ = try await client.trash(fileID: item.id)
            return
        }
        let finalName = conflict == nil
            ? item.name
            : MoveConflictPlanner.uniqueName(
                for: item.name,
                existingNames: siblings.map(\.name)
            )
        let sourceFolderPath = VaultPath.parent(of: item.path)
        let isCompanion = LiteCopyName.isCompanionName(item.name)
        let movesCompanions = !item.isDirectory && !isCompanion
        var sourceFolderID = item.parentID
        if movesCompanions, sourceFolderID == nil {
            sourceFolderID = try? await folderID(forPath: sourceFolderPath)
        }
        // 원본을 옮기기 전에 떠나는 폴더의 목록(사본 포함)을 읽어 둡니다.
        var beforeEntries: [VaultBrowserItem] = []
        if movesCompanions, let sourceFolderID {
            if let cached = moveListingCache[sourceFolderID] {
                beforeEntries = cached
            } else {
                beforeEntries = await rawFolderItems(folderID: sourceFolderID, path: sourceFolderPath) ?? []
                moveListingCache[sourceFolderID] = beforeEntries
            }
        }
        let currentParentID = item.parentID ?? sourceFolderID
        let addParents = currentParentID == destinationID ? [] : [destinationID]
        var removeParents: [String] = []
        if let currentParentID, currentParentID != destinationID {
            removeParents = [currentParentID]
        }
        _ = try await client.updateMetadata(
            fileID: item.id,
            name: finalName == item.name
                ? nil
                : crypt.encryptName(finalName.precomposedStringWithCanonicalMapping),
            addParents: addParents,
            removeParents: removeParents
        )
        if movesCompanions {
            await moveCompanions(
                CompanionMove(
                    oldSourceName: item.name,
                    newSourceName: finalName,
                    beforeEntries: beforeEntries,
                    destinationEntries: siblings,
                    fromFolderID: currentParentID,
                    toFolderID: destinationID
                ),
                client: client,
                crypt: crypt
            )
        }
    }

    /// 원본이 바뀐 이름·폴더로 옮겨질 때 사본을 따라 옮기는 데 필요한 정보입니다.
    private struct CompanionMove {
        var oldSourceName: String
        var newSourceName: String
        var beforeEntries: [VaultBrowserItem]
        var destinationEntries: [VaultBrowserItem]
        var fromFolderID: String?
        var toFolderID: String
    }

    /// 원본이 바뀐 이름·폴더로 옮겨질 때 같은 폴더의 사본도 따라 옮깁니다.
    ///
    /// 실패한 사본은 기록만 남기고 본 이동을 막지 않습니다.
    private func moveCompanions(
        _ move: CompanionMove,
        client: DriveClient,
        crypt: VaultCrypt
    ) async {
        let pairs = LiteCopyName.renameCompanionPairs(
            oldSourceName: move.oldSourceName,
            newSourceName: move.newSourceName,
            in: move.beforeEntries
        )
        guard !pairs.isEmpty else {
            return
        }
        let byName = Dictionary(move.beforeEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for pair in pairs {
            guard let companion = byName[pair.fromName] else {
                continue
            }
            let companionParentID = companion.parentID ?? move.fromFolderID
            let changesFolder = companionParentID.map { $0 != move.toFolderID } ?? false
            if !changesFolder, pair.fromName == pair.toName {
                continue
            }
            do {
                // 옮길 자리에 같은 이름의 사본이 이미 있으면 오래된 사본이므로 먼저 휴지통으로 보냅니다.
                if let existing = move.destinationEntries.first(where: {
                    !$0.isDirectory && $0.name == pair.toName && $0.id != companion.id
                }) {
                    do {
                        _ = try await client.trash(fileID: existing.id)
                    } catch {
                        AppActivityLog.logFailure(category: .browser, action: "옛 경량 사본 정리", error: error)
                    }
                }
                _ = try await client.updateMetadata(
                    fileID: companion.id,
                    name: pair.toName == pair.fromName
                        ? nil
                        : crypt.encryptName(pair.toName.precomposedStringWithCanonicalMapping),
                    addParents: changesFolder ? [move.toFolderID] : [],
                    removeParents: changesFolder ? (companionParentID.map { [$0] } ?? []) : []
                )
            } catch {
                AppActivityLog.logFailure(category: .browser, action: "경량 사본 옮기기", error: error)
            }
        }
    }

    private func copyOne(
        item: VaultBrowserItem,
        destinationPath: String,
        policy: MoveConflictPolicy,
        client: DriveClient,
        crypt: VaultCrypt
    ) async throws {
        let destinationID = try await folderID(forPath: destinationPath)
        let siblings = try await siblingItems(
            folderID: destinationID,
            destinationPath: destinationPath,
            client: client,
            crypt: crypt
        )
        let conflict = siblings.first {
            VaultNameValidator.nameKey($0.name) == VaultNameValidator.nameKey(item.name)
        }
        if let conflict, item.isDirectory, conflict.isDirectory, policy == .merge {
            let targetPath = VaultPath.appending(conflict.name, to: destinationPath)
            for child in try await childItems(
                of: item,
                client: client,
                crypt: crypt
            ) {
                try await copyOne(
                    item: child,
                    destinationPath: targetPath,
                    policy: .merge,
                    client: client,
                    crypt: crypt
                )
            }
            return
        }
        let finalName = conflict == nil
            ? item.name
            : MoveConflictPlanner.uniqueName(
                for: item.name,
                existingNames: siblings.map(\.name)
            )
        let encryptedName = try crypt.encryptName(
            finalName.precomposedStringWithCanonicalMapping
        )
        if item.isDirectory {
            let created = try await client.createFolder(
                name: encryptedName,
                parentID: destinationID
            )
            let targetPath = VaultPath.appending(finalName, to: destinationPath)
            // 새로 만든 폴더가 캐시에 없으므로 경로 매핑을 먼저 넣습니다.
            cachedItems.append(
                VaultBrowserItem(
                    id: created.id,
                    name: finalName,
                    isDirectory: true,
                    parentID: destinationID,
                    path: targetPath
                )
            )
            for child in try await childItems(
                of: item,
                client: client,
                crypt: crypt
            ) {
                try await copyOne(
                    item: child,
                    destinationPath: targetPath,
                    policy: policy,
                    client: client,
                    crypt: crypt
                )
            }
        } else {
            // 서버 복사라 암호문이 그대로 복제됩니다.
            _ = try await client.copyFile(
                fileID: item.id,
                name: encryptedName,
                parentID: destinationID
            )
        }
    }

    // MARK: - 내부 도우미

    /// 항목이 있는 폴더의 Drive ID입니다. `parentID`를 모르면 평문 경로로 찾습니다.
    private func resolvedFolderID(for item: VaultBrowserItem, folderPath: String) async throws -> String {
        if let parentID = item.parentID {
            return parentID
        }
        return try await folderID(forPath: folderPath)
    }

    /// 폴더 하나의 직속 항목 전부(숨김 경량 사본 포함)입니다. 실패해도 본 작업을 막지 않습니다.
    private func rawFolderItems(folderID: String, path: String) async -> [VaultBrowserItem]? {
        do {
            let listing = try await DriveVaultListing(client: makeClient(), crypt: makeCrypt())
            return try await listing.allDirectItems(folderID: folderID, path: path)
        } catch {
            AppActivityLog.log(category: .browser, level: .warning, message: "경량 사본 확인용 폴더 나열 실패")
            return nil
        }
    }

    /// 나열한 폴더에 낡거나 고아가 된 경량 사본이 있으면 백그라운드에서 Drive 휴지통으로 보냅니다.
    ///
    /// 폴더 경로마다 한 번만 돌고, 실패는 로그만 남기며 목록 표시를 막지 않습니다.
    private func scheduleStaleSweep(path: String, raw: [VaultBrowserItem]) {
        let staleNames = Set(LiteCopyName.staleCompanionNames(in: raw))
        guard !staleNames.isEmpty else {
            return
        }
        companionItemsByFolder[path]?.removeAll { staleNames.contains($0.name) }
        guard companionSweeps.insert(path).inserted else {
            return
        }
        let stale = raw.filter { !$0.isDirectory && staleNames.contains($0.name) }
        Task { [weak self] in
            guard let self else {
                return
            }
            await deleteStaleCompanions(stale, path: path)
        }
    }

    private func deleteStaleCompanions(_ items: [VaultBrowserItem], path: String) async {
        defer {
            companionSweeps.remove(path)
        }
        do {
            let client = try await makeClient()
            var removedIDs: Set<String> = []
            for item in items {
                do {
                    _ = try await client.trash(fileID: item.id)
                    removedIDs.insert(item.id)
                } catch {
                    AppActivityLog.logFailure(category: .browser, action: "낡은 경량 사본 정리", error: error)
                }
            }
            if !removedIDs.isEmpty {
                companionItemsByFolder[path]?.removeAll { removedIDs.contains($0.id) }
                AppActivityLog.log(category: .browser, message: "낡은 경량 사본 \(removedIDs.count)개를 정리했습니다")
            }
        } catch {
            AppActivityLog.log(category: .browser, level: .warning, message: "낡은 경량 사본 정리 건너뜀")
        }
    }

    /// 평문 경로에 해당하는 폴더의 Drive ID입니다.
    ///
    /// 캐시에 없으면 맨 위부터 한 단계씩 폴더를 열어 찾습니다.
    private func folderID(forPath path: String) async throws -> String {
        var currentID: String
        if let cachedRootFolderID {
            currentID = cachedRootFolderID
        } else {
            currentID = try await DriveVaultListing(client: makeClient(), crypt: makeCrypt()).rootFolderID()
            cachedRootFolderID = currentID
        }
        var currentPath = VaultPath.root
        for segment in VaultPath.segments(of: path) {
            let nextPath = VaultPath.appending(segment, to: currentPath)
            if let cached = cachedItems.first(where: { $0.isDirectory && $0.path == nextPath }) {
                currentID = cached.id
            } else {
                let items = try await loadDirectItems(folderID: currentID, path: currentPath)
                guard let folder = items.first(where: { $0.isDirectory && $0.path == nextPath }) else {
                    throw AppServiceError.vaultFolderNotFound
                }
                currentID = folder.id
            }
            currentPath = nextPath
        }
        return currentID
    }

    /// 올릴 폴더의 ID와 이미 있는 이름입니다. 휴지통에 들어간 폴더에는 올리지 않습니다.
    func uploadDestination(path: String) async throws -> (id: String, names: [String]) {
        let client = try await makeClient()
        let id = try await folderID(forPath: path)
        guard try await client.fileMetadata(id: id).trashed != true else {
            throw AppServiceError.vaultFolderNotFound
        }
        let items = try await siblingItems(
            folderID: id,
            destinationPath: path,
            client: client,
            crypt: makeCrypt()
        )
        return (id, items.map(\.name))
    }

    /// 대상 폴더 직속 항목을 Drive에서 직접 조회합니다(충돌 검사 기준).
    private func siblingItems(
        folderID: String,
        destinationPath: String,
        client: DriveClient,
        crypt: VaultCrypt
    ) async throws -> [VaultBrowserItem] {
        let files = try await client.listAllFiles(
            options: DriveListOptions(parentID: folderID, trashed: false)
        )
        return files.compactMap { file in
            guard let name = try? crypt.decryptName(file.name) else {
                return nil
            }
            return VaultBrowserItem(
                id: file.id,
                name: name,
                isDirectory: file.isFolder,
                parentID: folderID,
                path: VaultPath.appending(name, to: destinationPath)
            )
        }
    }

    /// 폴더 직속 하위 항목입니다. 복호화할 수 없는 항목이 있으면
    /// 병합·복사에서 조용히 빠뜨리지 않도록 오류로 알립니다.
    private func childItems(
        of folder: VaultBrowserItem,
        client: DriveClient,
        crypt: VaultCrypt
    ) async throws -> [VaultBrowserItem] {
        let files = try await client.listAllFiles(
            options: DriveListOptions(parentID: folder.id, trashed: false)
        )
        return try files.map { file in
            guard let name = try? crypt.decryptName(file.name) else {
                throw AppServiceError.vaultFolderNotFound
            }
            return VaultBrowserItem(
                id: file.id,
                name: name,
                isDirectory: file.isFolder,
                parentID: folder.id,
                path: VaultPath.appending(name, to: folder.path)
            )
        }
    }

    private func replaceCachedSubtreePaths(oldPath: String, newPath: String) {
        for index in cachedItems.indices where cachedItems[index].path.hasPrefix(oldPath + "/") {
            cachedItems[index].path = newPath
                + String(cachedItems[index].path.dropFirst(oldPath.count))
        }
    }
}

// swiftlint:enable type_body_length function_body_length
