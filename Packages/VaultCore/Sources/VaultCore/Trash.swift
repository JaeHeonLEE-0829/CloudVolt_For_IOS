import DriveClient
import Foundation
import VaultCrypto

/// 휴지통 항목입니다. 이름/원래 경로는 복호화된 평문이며,
/// 복호화할 수 없으면 `decryptedName`이 `nil`입니다.
public struct VaultTrashItem: Equatable, Identifiable, Sendable {
    public var id: String
    public var decryptedName: String?
    /// 원래 위치의 평문 경로입니다. 조상을 확인할 수 없으면 `nil`입니다.
    public var originalPath: String?
    public var isDirectory: Bool
    public var size: Int64
    public var trashedAt: Date?
    public var modifiedAt: Date?
    public var parentID: String?
    /// 암호화된 원본 이름입니다. 충돌 검사의 폴백으로만 쓰고 화면에 노출하지 않습니다.
    public var encryptedName: String
    /// 부모 체인 깊이입니다. 제한(60)을 넘으면 복원을 막습니다.
    public var depth: Int
    public var explicitlyTrashed: Bool

    public init(
        id: String,
        decryptedName: String?,
        originalPath: String?,
        isDirectory: Bool,
        size: Int64 = 0,
        trashedAt: Date? = nil,
        modifiedAt: Date? = nil,
        parentID: String? = nil,
        encryptedName: String,
        depth: Int = 0,
        explicitlyTrashed: Bool = true
    ) {
        self.id = id
        self.decryptedName = decryptedName.map { VaultNameNormalizer().normalizedName($0) }
        self.originalPath = originalPath.map(VaultPath.normalized)
        self.isDirectory = isDirectory
        self.size = size
        self.trashedAt = trashedAt
        self.modifiedAt = modifiedAt
        self.parentID = parentID
        self.encryptedName = encryptedName
        self.depth = depth
        self.explicitlyTrashed = explicitlyTrashed
    }

    /// 화면 표시 이름입니다. 복호화 실패 항목은 암호화 이름을 노출하지 않습니다.
    public var displayName: String {
        decryptedName ?? "복호화할 수 없는 항목"
    }

    public var canDecrypt: Bool {
        decryptedName != nil
    }

    public var kind: VaultFileKind {
        VaultFileKind.classify(name: decryptedName ?? "", isDirectory: isDirectory)
    }
}

/// 휴지통 목록 결과입니다. 제한 초과 시 잘렸음을 명시합니다.
public struct VaultTrashListing: Equatable, Sendable {
    public var items: [VaultTrashItem]
    /// 서버에서 확인한 전체 개수입니다.
    public var totalCount: Int
    /// 최대 항목 수 제한으로 일부가 빠졌는지 여부입니다.
    public var isTruncated: Bool
    public var undecryptableCount: Int

    public init(
        items: [VaultTrashItem],
        totalCount: Int,
        isTruncated: Bool,
        undecryptableCount: Int
    ) {
        self.items = items
        self.totalCount = totalCount
        self.isTruncated = isTruncated
        self.undecryptableCount = undecryptableCount
    }
}

/// 복원 충돌 정책입니다. 자동 덮어쓰기는 어떤 경우에도 하지 않습니다.
public enum TrashRestorePolicy: String, CaseIterable, Equatable, Sendable {
    /// 충돌하면 해당 항목을 건너뛰고 실패로 보고합니다.
    case failOnConflict
    /// `이름 (1).ext`로 바꿔 둘 다 유지합니다.
    case keepBoth

    public var koreanTitle: String {
        switch self {
        case .failOnConflict: "충돌 시 건너뛰기"
        case .keepBoth: "둘 다 유지"
        }
    }
}

/// 휴지통 작업 결과입니다. 실패 사유에 파일 ID를 담지 않습니다.
public struct TrashOperationResult: Equatable, Sendable {
    public struct Failure: Equatable, Sendable {
        public var itemID: String
        public var message: String

        public init(itemID: String, message: String) {
            self.itemID = itemID
            self.message = message
        }
    }

    public var succeededIDs: [String]
    public var failures: [Failure]

    public init(succeededIDs: [String] = [], failures: [Failure] = []) {
        self.succeededIDs = succeededIDs
        self.failures = failures
    }

    public var isFullySuccessful: Bool {
        failures.isEmpty
    }
}

/// 휴지통 엔진이 의존하는 Drive 경계입니다. 테스트는 Mock으로 대체합니다.
public protocol TrashDriveServicing: Sendable {
    func listTrashedFiles() async throws -> [DriveFile]
    func children(ofParentID parentID: String) async throws -> [DriveFile]
    func fileMetadata(id: String) async throws -> DriveFile
    func restoreFromTrash(fileID: String) async throws
    func rename(fileID: String, encryptedName: String) async throws
    func deletePermanently(fileID: String) async throws
}

/// `DriveClient`를 휴지통 경계에 맞추는 어댑터입니다.
public struct DriveClientTrashService: TrashDriveServicing {
    private let client: DriveClient

    public init(client: DriveClient) {
        self.client = client
    }

    public func listTrashedFiles() async throws -> [DriveFile] {
        try await client.listTrashedFiles()
    }

    public func children(ofParentID parentID: String) async throws -> [DriveFile] {
        try await client.listAllFiles(
            options: DriveListOptions(parentID: parentID, trashed: false)
        )
    }

    public func fileMetadata(id: String) async throws -> DriveFile {
        try await client.fileMetadata(id: id)
    }

    public func restoreFromTrash(fileID: String) async throws {
        _ = try await client.restoreFromTrash(fileID: fileID)
    }

    public func rename(fileID: String, encryptedName: String) async throws {
        _ = try await client.rename(fileID: fileID, name: encryptedName)
    }

    public func deletePermanently(fileID: String) async throws {
        try await client.deletePermanently(fileID: fileID)
    }
}

/// Google Drive 휴지통 엔진입니다. (PRD 5.8)
///
/// 정책:
/// - 최대 20,000항목, 깊이 60단계까지 다룹니다. 초과분은 잘렸음을 표시하고,
///   깊이 초과 항목은 목록에는 보이지만 복원을 막습니다.
/// - 이름 복호화 실패 항목은 암호화 이름을 노출하지 않고
///   "복호화할 수 없는 항목"으로 표시합니다. 영구 삭제/비우기는 가능하고,
///   복원은 암호화 이름 동등성으로 충돌을 검사해 허용합니다
///   (다른 비밀번호 보관함 항목일 수 있어 경고 대상입니다).
/// - 복원 충돌 시 자동 덮어쓰기는 절대 하지 않습니다.
public struct VaultTrashEngine: Sendable {
    public static let maximumItemCount = 20_000
    public static let maximumDepth = 60

    private let service: any TrashDriveServicing
    private let crypt: VaultCrypt
    private let vaultRootID: String
    private let maximumItemCount: Int
    private let maximumDepth: Int

    public init(
        service: any TrashDriveServicing,
        crypt: VaultCrypt,
        vaultRootID: String,
        maximumItemCount: Int = VaultTrashEngine.maximumItemCount,
        maximumDepth: Int = VaultTrashEngine.maximumDepth
    ) {
        self.service = service
        self.crypt = crypt
        self.vaultRootID = vaultRootID
        self.maximumItemCount = max(1, maximumItemCount)
        self.maximumDepth = max(1, maximumDepth)
    }

    /// 휴지통 목록을 복호화해 돌려줍니다. 삭제 시각 최신순입니다.
    ///
    /// Drive 휴지통 목록은 계정 전체를 담으므로, 부모 체인이 보관함
    /// 루트로 이어지는 항목만 남깁니다. 체인을 확인할 수 없는 항목은
    /// 보관함 밖으로 보고 제외합니다(보관함 밖 파일을 보여 주거나
    /// 지우는 쪽이 더 위험합니다).
    public func loadListing() async throws -> VaultTrashListing {
        let allFiles = try await service.listTrashedFiles()
        let allByID = Dictionary(allFiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var metadataCache: [String: DriveFile?] = [:]
        var files: [DriveFile] = []
        for file in allFiles {
            let inVault = try await isInVault(
                parentID: file.parents?.first,
                knownByID: allByID,
                metadataCache: &metadataCache
            )
            if inVault {
                files.append(file)
            }
        }
        let sorted = files.sorted {
            ($0.trashedTime ?? .distantPast) > ($1.trashedTime ?? .distantPast)
        }
        let totalCount = sorted.count
        let page = Array(sorted.prefix(maximumItemCount))
        // 보관함 안인지 확인하며 읽은 살아 있는 상위 폴더도 원래 경로를 보여 주는 데 씁니다.
        let ancestors = allByID.merging(metadataCache.compactMapValues(\.self)) { trashed, _ in trashed }
        return makeListing(page: page, totalCount: totalCount, ancestors: ancestors)
    }

    /// 정렬·상한 적용이 끝난 페이지로 목록 항목을 만듭니다.
    private func makeListing(
        page: [DriveFile],
        totalCount: Int,
        ancestors: [String: DriveFile]
    ) -> VaultTrashListing {
        var folderNames: [String: String] = [:]
        var items: [VaultTrashItem] = []
        items.reserveCapacity(page.count)
        var undecryptableCount = 0
        for file in page {
            let decryptedName = try? crypt.decryptName(file.name)
            if decryptedName == nil {
                undecryptableCount += 1
            }
            let ancestry = resolveAncestry(of: file, byID: ancestors, folderNames: &folderNames)
            let originalPath = decryptedName.flatMap { name in
                ancestry.parentPath.map { VaultPath.appending(name, to: $0) }
            }
            items.append(
                VaultTrashItem(
                    id: file.id,
                    decryptedName: decryptedName,
                    originalPath: originalPath,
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
        }
        return VaultTrashListing(
            items: items,
            totalCount: totalCount,
            isTruncated: totalCount > page.count,
            undecryptableCount: undecryptableCount
        )
    }

    /// 선택 항목을 원래 위치로 복원합니다.
    public func restore(
        items: [VaultTrashItem],
        policy: TrashRestorePolicy = .failOnConflict
    ) async -> TrashOperationResult {
        var result = TrashOperationResult()
        // 같은 부모에 여러 항목을 복원할 때 예약 이름을 누적합니다.
        var reservedNamesByParent: [String: [String]] = [:]
        // 폴더를 먼저 되살려야 함께 고른 안의 항목이 휴지통에 남지 않습니다.
        for item in items.sorted(by: { $0.depth < $1.depth }) {
            do {
                try await restoreOne(
                    item,
                    policy: policy,
                    reservedNamesByParent: &reservedNamesByParent
                )
                result.succeededIDs.append(item.id)
            } catch {
                result.failures.append(
                    TrashOperationResult.Failure(
                        itemID: item.id,
                        message: Self.koreanMessage(for: error)
                    )
                )
            }
        }
        return result
    }

    public func deletePermanently(items: [VaultTrashItem]) async -> TrashOperationResult {
        var result = TrashOperationResult()
        var metadataCache: [String: DriveFile?] = [:]
        // 폴더를 먼저 지우면 함께 고른 안의 항목이 이미 없어져 실패로 보이므로 안쪽부터 지웁니다.
        for item in items.sorted(by: { $0.depth > $1.depth }) {
            do {
                let inVault = try await isInVault(
                    parentID: item.parentID,
                    knownByID: [:],
                    metadataCache: &metadataCache
                )
                guard inVault else {
                    throw RestoreError.outsideVault
                }
                try await service.deletePermanently(fileID: item.id)
                result.succeededIDs.append(item.id)
            } catch DriveError.notFound {
                // 이미 없어진 항목입니다.
                result.succeededIDs.append(item.id)
            } catch {
                result.failures.append(
                    TrashOperationResult.Failure(
                        itemID: item.id,
                        message: Self.koreanMessage(for: error)
                    )
                )
            }
        }
        return result
    }

    /// 보관함 휴지통 비우기입니다. 호출 전에 사용자 확인이 필요합니다.
    ///
    /// 계정 전체 휴지통을 비우는 Drive API는 쓰지 않습니다. 보관함
    /// 범위로 좁힌 목록에서 명시적으로 삭제된 항목만 항목별로 영구
    /// 삭제합니다(폴더를 지우면 하위 항목도 함께 지워집니다).
    /// 목록이 상한으로 잘렸으면 남은 항목은 다시 비우기로 지웁니다.
    public func emptyTrash() async throws {
        let listing = try await loadListing()
        let explicit = listing.items.filter(\.explicitlyTrashed)
        let targets = explicit.isEmpty ? listing.items : explicit
        let result = await deletePermanently(items: targets)
        if !result.failures.isEmpty {
            throw RestoreError.emptyTrashIncomplete(count: result.failures.count)
        }
    }

    // MARK: - 내부

    private enum RestoreError: Error, LocalizedError {
        case depthExceeded
        case conflict
        case missingParent
        case parentTrashed
        case outsideVault
        case emptyTrashIncomplete(count: Int)

        var errorDescription: String? {
            switch self {
            case .depthExceeded:
                "폴더 깊이가 너무 깊어 복원할 수 없어요."
            case .conflict:
                "원래 위치에 같은 이름이 있어 복원하지 않았어요."
            case .missingParent:
                "원래 위치를 찾을 수 없어 복원하지 않았어요."
            case .parentTrashed:
                "원래 폴더도 휴지통에 있어요. 그 폴더를 먼저 복원해 주세요."
            case .outsideVault:
                "보관함 밖 항목이라 처리하지 않았어요."
            case let .emptyTrashIncomplete(count):
                "휴지통 항목 \(count)개를 지우지 못했어요. 다시 시도해 주세요."
            }
        }
    }
}

extension VaultTrashEngine {
    private func restoreOne(
        _ item: VaultTrashItem,
        policy: TrashRestorePolicy,
        reservedNamesByParent: inout [String: [String]]
    ) async throws {
        guard item.depth <= maximumDepth else {
            throw RestoreError.depthExceeded
        }
        var metadataCache: [String: DriveFile?] = [:]
        let inVault = try await isInVault(
            parentID: item.parentID,
            knownByID: [:],
            metadataCache: &metadataCache
        )
        guard inVault else {
            throw RestoreError.outsideVault
        }
        guard let parentID = item.parentID else {
            throw RestoreError.missingParent
        }
        guard metadataCache[parentID]??.trashed != true else {
            throw RestoreError.parentTrashed
        }
        let siblings = try await service.children(ofParentID: parentID)
            .filter { !$0.trashed && $0.id != item.id }
        let siblingNames = siblings.compactMap { try? crypt.decryptName($0.name) }
        let reserved = reservedNamesByParent[parentID] ?? []

        if let name = item.decryptedName {
            let existingKeys = Set((siblingNames + reserved).map(VaultNameValidator.nameKey))
            if existingKeys.contains(VaultNameValidator.nameKey(name)) {
                switch policy {
                case .failOnConflict:
                    throw RestoreError.conflict
                case .keepBoth:
                    let unique = MoveConflictPlanner.uniqueName(
                        for: name,
                        existingNames: siblingNames + reserved
                    )
                    try await service.restoreFromTrash(fileID: item.id)
                    try await service.rename(
                        fileID: item.id,
                        encryptedName: crypt.encryptName(unique)
                    )
                    reservedNamesByParent[parentID] = reserved + [unique]
                    return
                }
            }
            try await service.restoreFromTrash(fileID: item.id)
            reservedNamesByParent[parentID] = reserved + [name]
        } else {
            // 복호화 실패 항목: 암호화 이름이 같은 형제가 있으면 충돌로 봅니다.
            if siblings.contains(where: { $0.name == item.encryptedName }) {
                throw RestoreError.conflict
            }
            try await service.restoreFromTrash(fileID: item.id)
        }
    }

    /// 부모 체인이 보관함 루트로 이어지는지 확인합니다.
    ///
    /// 휴지통 목록 안의 조상은 목록으로, 살아 있는 조상 폴더는
    /// 메타데이터 조회(캐시됨)로 따라갑니다. 순환·없어진 폴더·부모
    /// 없음은 보관함 밖으로 판정하고, 연결 오류는 그대로 던집니다.
    private func isInVault(
        parentID: String?,
        knownByID: [String: DriveFile],
        metadataCache: inout [String: DriveFile?]
    ) async throws -> Bool {
        var currentID = parentID
        var visited: Set<String> = []
        while let id = currentID {
            if id == vaultRootID {
                return true
            }
            guard !visited.contains(id), visited.count <= 500 else {
                return false
            }
            visited.insert(id)
            let parent: DriveFile?
            if let known = knownByID[id] {
                parent = known
            } else if let cached = metadataCache[id] {
                parent = cached
            } else {
                parent = try await ancestor(id: id)
                metadataCache[id] = .some(parent)
            }
            guard let parent else {
                return false
            }
            currentID = parent.parents?.first
        }
        return false
    }

    /// 없거나 볼 수 없는 폴더면 `nil`입니다. 연결 오류를 "없음"으로 보면 휴지통이 빈 것처럼 보입니다.
    private func ancestor(id: String) async throws -> DriveFile? {
        do {
            return try await service.fileMetadata(id: id)
        } catch DriveError.notFound, DriveError.forbidden {
            return nil
        }
    }

    /// 부모 체인을 따라 원래 경로와 깊이를 구합니다. 이미 읽은 폴더만 쓰고 Drive를 더 부르지 않습니다.
    /// 이름을 풀 수 없는 폴더가 끼어 있으면 경로는 `nil`이고 깊이만 셉니다.
    private func resolveAncestry(
        of file: DriveFile,
        byID: [String: DriveFile],
        folderNames: inout [String: String]
    ) -> (parentPath: String?, depth: Int) {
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
                  let parent = byID[currentParentID]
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

    private static func koreanMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            return message
        }
        return "작업 중 문제가 생겼어요. 잠시 후 다시 시도해 주세요."
    }
}

/// 최근 삭제/복원 마커입니다. (PRD 5.8)
public struct TrashActivityMarker: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case deleted
        case restored

        public var koreanTitle: String {
            switch self {
            case .deleted: "최근 삭제"
            case .restored: "최근 복원"
            }
        }
    }

    public var itemID: String
    public var kind: Kind
    public var occurredAt: Date

    public init(itemID: String, kind: Kind, occurredAt: Date) {
        self.itemID = itemID
        self.kind = kind
        self.occurredAt = occurredAt
    }

    /// 마커 표시 기간(24시간) 안인지 여부입니다.
    public func isRecent(now: Date = Date()) -> Bool {
        now.timeIntervalSince(occurredAt) >= 0
            && now.timeIntervalSince(occurredAt) < 24 * 60 * 60
    }

    /// 삭제 시각 기준 최근 삭제 마커를 만듭니다.
    public static func recentlyDeleted(item: VaultTrashItem) -> TrashActivityMarker? {
        guard let trashedAt = item.trashedAt else {
            return nil
        }
        return TrashActivityMarker(itemID: item.id, kind: .deleted, occurredAt: trashedAt)
    }
}
