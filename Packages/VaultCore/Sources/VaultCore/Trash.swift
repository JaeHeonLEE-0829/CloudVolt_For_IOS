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

/// 휴지통 목록 결과입니다. 항목이 많아도 빠짐없이 담습니다.
public struct VaultTrashListing: Equatable, Sendable {
    public var items: [VaultTrashItem]
    public var undecryptableCount: Int
    /// 지금까지 읽은 휴지통 항목 수입니다. 보여 주지 않는 항목도 셉니다.
    public var readCount: Int
    /// `false`이면 아직 읽는 중이거나 일부를 읽지 못했습니다.
    public var isComplete: Bool

    public init(
        items: [VaultTrashItem],
        undecryptableCount: Int,
        readCount: Int = 0,
        isComplete: Bool = true
    ) {
        self.items = items
        self.undecryptableCount = undecryptableCount
        self.readCount = readCount
        self.isComplete = isComplete
    }
}

/// 휴지통을 비우는 진행 상황입니다.
public enum TrashProgress: Equatable, Sendable {
    case reading(count: Int)
    case deleting(done: Int, total: Int)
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
    func trashPage(of slice: DriveListSlice, pageToken: String?) async throws -> DriveFileListResponse
    func children(ofParentID parentID: String) async throws -> [DriveFile]
    func fileMetadata(id: String) async throws -> DriveFile
    func restoreFromTrash(fileID: String) async throws
    func rename(fileID: String, encryptedName: String) async throws
    func deletePermanently(fileID: String) async throws
}

/// `DriveClient`를 휴지통 경계에 맞추는 어댑터입니다.
public struct DriveClientTrashService: TrashDriveServicing {
    private let client: DriveClient
    private let pace = DriveRequestPace.trash

    public init(client: DriveClient) {
        self.client = client
    }

    public func trashPage(of slice: DriveListSlice, pageToken: String?) async throws -> DriveFileListResponse {
        try await pace.wait()
        return try await client.listPage(of: slice, pageToken: pageToken)
    }

    public func children(ofParentID parentID: String) async throws -> [DriveFile] {
        try await client.listAllFiles(
            options: DriveListOptions(parentID: parentID, trashed: false)
        )
    }

    public func fileMetadata(id: String) async throws -> DriveFile {
        try await pace.wait()
        return try await client.fileMetadata(id: id)
    }

    public func restoreFromTrash(fileID: String) async throws {
        _ = try await client.restoreFromTrash(fileID: fileID)
    }

    public func rename(fileID: String, encryptedName: String) async throws {
        _ = try await client.rename(fileID: fileID, name: encryptedName)
    }

    public func deletePermanently(fileID: String) async throws {
        try await pace.wait()
        try await client.deletePermanently(fileID: fileID)
    }
}

/// Google Drive 휴지통 엔진입니다. (PRD 5.8)
///
/// 정책:
/// - 항목 수는 제한하지 않습니다. 잘라 내면 나머지를 복원하거나 비울 수 없습니다.
/// - 깊이 60단계를 넘는 항목은 목록에는 보이지만 복원을 막습니다.
/// - 이름 복호화 실패 항목은 암호화 이름을 노출하지 않고
///   "복호화할 수 없는 항목"으로 표시합니다. 영구 삭제/비우기는 가능하고,
///   복원은 암호화 이름 동등성으로 충돌을 검사해 허용합니다
///   (다른 비밀번호 보관함 항목일 수 있어 경고 대상입니다).
/// - 복원 충돌 시 자동 덮어쓰기는 절대 하지 않습니다.
public struct VaultTrashEngine: Sendable {
    public static let maximumDepth = 60

    /// 한꺼번에 지우는 항목 수입니다.
    static let maximumConcurrentDeletes = 4

    let service: any TrashDriveServicing
    let crypt: VaultCrypt
    let vaultRootID: String
    let maximumDepth: Int
    /// 기기의 이름 색인에서 폴더를 찾습니다. 목록을 보여 줄 때만 쓰고, 되살리거나 지우기 전에는 Drive에 묻습니다.
    public var indexedFolders: @Sendable ([String]) async -> [VaultBrowserItem] = { _ in [] }

    public init(
        service: any TrashDriveServicing,
        crypt: VaultCrypt,
        vaultRootID: String,
        maximumDepth: Int = VaultTrashEngine.maximumDepth
    ) {
        self.service = service
        self.crypt = crypt
        self.vaultRootID = vaultRootID
        self.maximumDepth = max(1, maximumDepth)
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
        let ordered = items.sorted { $0.depth < $1.depth }
        for (index, item) in ordered.enumerated() {
            do {
                try await restoreOne(
                    item,
                    policy: policy,
                    reservedNamesByParent: &reservedNamesByParent
                )
                result.succeededIDs.append(item.id)
            } catch {
                if Self.recordFailure(error, of: item, remaining: ordered[(index + 1)...], in: &result) {
                    break
                }
            }
        }
        return result
    }

    /// 고른 항목을 영구 삭제합니다. 지울 때마다 `onProgress`로 끝난 개수를 알립니다.
    public func deletePermanently(
        items: [VaultTrashItem],
        onProgress: @Sendable (Int) async -> Void = { _ in }
    ) async -> TrashOperationResult {
        var result = TrashOperationResult()
        let ancestors = TrashAncestors(service: service)
        // 폴더를 먼저 지우면 함께 고른 안의 항목이 이미 없어져 실패로 보이므로 안쪽부터 지웁니다.
        // 같은 깊이끼리는 서로 품지 않아 동시에 지워도 됩니다.
        var remaining = items.sorted { $0.depth > $1.depth }[...]
        while let depth = remaining.first?.depth {
            await withTaskGroup(of: (item: VaultTrashItem, error: (any Error)?).self) { group in
                var running = 0
                while true {
                    while running < Self.maximumConcurrentDeletes, remaining.first?.depth == depth, let item = remaining.popFirst() {
                        running += 1
                        group.addTask { await (item, deleteOne(item, ancestors: ancestors)) }
                    }
                    guard let (item, error) = await group.next() else {
                        break
                    }
                    running -= 1
                    if let error {
                        if Self.recordFailure(error, of: item, remaining: remaining, in: &result) {
                            remaining = []
                        }
                    } else {
                        result.succeededIDs.append(item.id)
                    }
                    await onProgress(result.succeededIDs.count + result.failures.count)
                }
            }
        }
        return result
    }

    /// 지우기 직전에 Drive에 물어 보관함 안이고 아직 휴지통에 있는 항목만 지웁니다.
    private func deleteOne(_ item: VaultTrashItem, ancestors: TrashAncestors) async -> (any Error)? {
        do {
            guard try await isInVault(parentID: item.parentID, ancestors: ancestors) else {
                throw RestoreError.outsideVault
            }
            // 목록을 읽은 뒤 다른 기기에서 되살린 파일을 지우면 안 됩니다.
            guard try await service.fileMetadata(id: item.id).trashed else {
                throw RestoreError.notTrashed
            }
            try await service.deletePermanently(fileID: item.id)
            return nil
        } catch DriveError.notFound {
            // 이미 없어진 항목입니다.
            return nil
        } catch {
            return error
        }
    }

    /// 보관함 휴지통 비우기입니다. 호출 전에 사용자 확인이 필요합니다.
    ///
    /// 계정 전체 휴지통을 비우는 Drive API는 쓰지 않습니다. 보관함
    /// 범위로 좁힌 목록에서 명시적으로 삭제된 항목만 항목별로 영구
    /// 삭제합니다(폴더를 지우면 하위 항목도 함께 지워집니다).
    /// 목록을 끝까지 새로 읽지 못하면 아무것도 지우지 않고,
    /// 하나라도 못 지웠으면 남은 개수와 이유를 담아 오류를 던집니다.
    public func emptyTrash(onProgress: @escaping @Sendable (TrashProgress) async -> Void = { _ in }) async throws {
        await onProgress(.reading(count: 0))
        let (listing, failure) = try await readListing { await onProgress(.reading(count: $0.readCount)) }
        if let failure {
            throw failure
        }
        let explicit = listing.items.filter(\.explicitlyTrashed)
        let targets = explicit.isEmpty ? listing.items : explicit
        await onProgress(.deleting(done: 0, total: targets.count))
        let result = await deletePermanently(items: targets) {
            await onProgress(.deleting(done: $0, total: targets.count))
        }
        if let first = result.failures.first {
            throw RestoreError.emptyTrashIncomplete(count: result.failures.count, reason: first.message)
        }
    }

    // MARK: - 내부

    private enum RestoreError: Error, LocalizedError {
        case depthExceeded
        case conflict
        case missingParent
        case parentTrashed
        case outsideVault
        case notTrashed
        case emptyTrashIncomplete(count: Int, reason: String)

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
            case .notTrashed:
                "이제 휴지통에 없는 항목이라 지우지 않았어요. 목록을 새로 고쳐 주세요."
            case let .emptyTrashIncomplete(count, reason):
                "휴지통 항목 \(count)개가 아직 남아 있어요. \(reason)"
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
        let ancestors = TrashAncestors(service: service)
        guard try await isInVault(parentID: item.parentID, ancestors: ancestors) else {
            throw RestoreError.outsideVault
        }
        guard let parentID = item.parentID else {
            throw RestoreError.missingParent
        }
        if parentID != vaultRootID, try await ancestors.folder(id: parentID)?.trashed == true {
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

    /// 부모 체인이 보관함 루트로 이어지는지 Drive에 물어 확인합니다.
    ///
    /// 순환·없어진 폴더·부모 없음은 보관함 밖으로 판정하고, 연결 오류는 그대로 던집니다.
    private func isInVault(parentID: String?, ancestors: TrashAncestors) async throws -> Bool {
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
            guard let parent = try await ancestors.folder(id: id) else {
                return false
            }
            currentID = parent.parents?.first
        }
        return false
    }

    /// 실패를 기록하고, 남은 항목을 더 처리하지 말아야 하면 `true`를 돌려줍니다.
    ///
    /// Drive가 요청을 막았거나 연결이 없거나 취소되면 나머지도 똑같이 실패하고, 계속 보내면
    /// 막힌 시간만 길어집니다. 그때는 남은 항목도 모두 실패로 알립니다.
    private static func recordFailure(
        _ error: Error,
        of item: VaultTrashItem,
        remaining: ArraySlice<VaultTrashItem>,
        in result: inout TrashOperationResult
    ) -> Bool {
        let stops = stopsEverything(error)
        let message = koreanMessage(for: error)
        result.failures += ([item] + (stops ? remaining : [])).map {
            TrashOperationResult.Failure(itemID: $0.id, message: message)
        }
        return stops
    }

    static func stopsEverything(_ error: any Error) -> Bool {
        switch error {
        case DriveError.rateLimited, DriveError.networkUnavailable, DriveError.unauthorized, is CancellationError:
            true
        default:
            false
        }
    }

    private static func koreanMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            return message
        }
        return "작업 중 문제가 생겼어요. 잠시 후 다시 시도해 주세요."
    }
}

/// 상위 폴더를 Drive에 묻습니다. 동시에 물어도 같은 폴더는 한 번만 묻습니다.
actor TrashAncestors {
    private let service: any TrashDriveServicing
    private var requests: [String: Task<DriveFile?, any Error>] = [:]

    init(service: any TrashDriveServicing) {
        self.service = service
    }

    /// 없거나 볼 수 없는 폴더면 `nil`입니다. 연결 오류를 "없음"으로 보면 휴지통이 빈 것처럼 보입니다.
    func folder(id: String) async throws -> DriveFile? {
        let service = service
        let request = requests[id] ?? Task {
            do {
                return try await service.fileMetadata(id: id)
            } catch DriveError.notFound, DriveError.forbidden {
                return nil
            }
        }
        requests[id] = request
        do {
            return try await request.value
        } catch {
            requests[id] = nil
            throw error
        }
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
