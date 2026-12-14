// swiftlint:disable type_body_length function_body_length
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

    init(
        makeClient: @escaping @Sendable () async throws -> DriveClient,
        makeCrypt: @escaping @Sendable () async throws -> VaultCrypt
    ) {
        self.makeClient = makeClient
        self.makeCrypt = makeCrypt
    }

    // MARK: - 목록

    /// 보관함 항목 전체 목록을 불러와 캐시합니다.
    ///
    /// `onPartial`이 있으면 깊이 단계마다 누적 부분 목록(첫 단계는
    /// 루트 직속 항목)을 먼저 전달합니다.
    func loadItems(
        onPartial: (@Sendable ([VaultBrowserItem]) async -> Void)? = nil
    ) async throws -> [VaultBrowserItem] {
        do {
            let listing = try await DriveVaultListing(
                client: makeClient(),
                crypt: makeCrypt()
            )
            let result = try await listing.browserItems(onPartial: onPartial)
            cachedRootFolderID = result.rootFolderID
            cachedItems = result.items
            AppActivityLog.log(
                category: .browser,
                message: "실제 Drive 보관함 목록 \(result.items.count)개 불러옴"
            )
            return result.items
        } catch {
            AppActivityLog.logFailure(
                category: .browser,
                action: "보관함 목록 불러오기",
                error: error
            )
            throw error
        }
    }

    /// 폴더 하나의 직속 항목만 바로 불러옵니다.
    ///
    /// 전체 목록(`loadItems`)이 도는 중에도 따로 호출할 수 있습니다.
    /// 결과는 경로→Drive ID 캐시에도 합쳐, 방금 연 폴더 안에서 폴더
    /// 생성·이동 대상을 찾을 수 있게 합니다.
    /// - Parameters:
    ///   - folderID: 폴더의 Drive ID입니다. 루트는 `nil`입니다.
    ///   - path: 폴더의 평문 경로입니다.
    func loadFolderItems(
        folderID: String?,
        path: String
    ) async throws -> [VaultBrowserItem] {
        do {
            let listing = try await DriveVaultListing(
                client: makeClient(),
                crypt: makeCrypt()
            )
            let resolvedID: String
            if let folderID {
                resolvedID = folderID
            } else if let cachedRootFolderID {
                resolvedID = cachedRootFolderID
            } else {
                resolvedID = try await listing.rootFolderID()
                cachedRootFolderID = resolvedID
            }
            let items = try await listing.directItems(folderID: resolvedID, path: path)
            let itemIDs = Set(items.map(\.id))
            cachedItems.removeAll { $0.parentID == resolvedID || itemIDs.contains($0.id) }
            cachedItems.append(contentsOf: items)
            return items
        } catch {
            AppActivityLog.logFailure(
                category: .browser,
                action: "폴더 하나 불러오기",
                error: error
            )
            throw error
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

    func rename(item: VaultBrowserItem, newName: String) async throws -> VaultBrowserItem {
        let client = try await makeClient()
        let crypt = try await makeCrypt()
        let updated = try await client.rename(
            fileID: item.id,
            name: crypt.encryptName(newName.precomposedStringWithCanonicalMapping)
        )
        var renamed = item
        renamed.name = newName
        renamed.path = VaultPath.appending(newName, to: VaultPath.parent(of: item.path))
        renamed.modifiedAt = updated.modifiedTime ?? item.modifiedAt
        replaceCachedSubtreePaths(oldPath: item.path, newPath: renamed.path)
        if let index = cachedItems.firstIndex(where: { $0.id == item.id }) {
            cachedItems[index] = renamed
        }
        return renamed
    }

    func trash(items: [VaultBrowserItem]) async throws {
        let client = try await makeClient()
        for item in items {
            _ = try await client.trash(fileID: item.id)
        }
        let ids = Set(items.map(\.id))
        let paths = items.map(\.path)
        cachedItems.removeAll { cached in
            ids.contains(cached.id)
                || paths.contains { cached.path.hasPrefix($0 + "/") }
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
            // 폴더를 휴지통으로 보냅니다.
            let targetPath = VaultPath.appending(conflict.name, to: destinationPath)
            for child in try await childItems(
                of: item,
                client: client,
                crypt: crypt
            ) {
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
        let currentParentID = item.parentID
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

    /// 평문 경로에 해당하는 폴더의 Drive ID입니다.
    ///
    /// 캐시에 없으면 목록을 다시 불러온 뒤 한 번 더 찾습니다.
    private func folderID(forPath path: String) async throws -> String {
        let normalized = VaultPath.normalized(path)
        if normalized == VaultPath.root {
            if let cachedRootFolderID {
                return cachedRootFolderID
            }
            _ = try await loadItems()
            guard let cachedRootFolderID else {
                throw AppServiceError.vaultFolderNotFound
            }
            return cachedRootFolderID
        }
        if let folder = cachedItems.first(where: { $0.isDirectory && $0.path == normalized }) {
            return folder.id
        }
        _ = try await loadItems()
        guard let folder = cachedItems.first(
            where: { $0.isDirectory && $0.path == normalized }
        ) else {
            throw AppServiceError.vaultFolderNotFound
        }
        return folder.id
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
