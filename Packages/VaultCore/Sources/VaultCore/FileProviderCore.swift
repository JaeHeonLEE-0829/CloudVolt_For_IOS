import Foundation

/// 파일 프로바이더 항목 식별자입니다.
///
/// 루트와 작업 집합(working set)은 `NSFileProviderItemIdentifier`의
/// 원본 문자열을 그대로 써서 어댑터가 변환 없이 매핑할 수 있게 합니다.
public enum FileProviderIdentifier: Equatable, Sendable {
    case root
    case workingSet
    case item(String)

    public var rawValue: String {
        switch self {
        case .root:
            "NSFileProviderRootContainerItemIdentifier"
        case .workingSet:
            "NSFileProviderWorkingSetContainerItemIdentifier"
        case let .item(id):
            id
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "NSFileProviderRootContainerItemIdentifier":
            self = .root
        case "NSFileProviderWorkingSetContainerItemIdentifier":
            self = .workingSet
        default:
            self = .item(rawValue)
        }
    }
}

/// 파일 프로바이더가 열거하는 항목의 코어 모델입니다.
public struct VaultFileProviderItemModel: Equatable, Sendable, Identifiable {
    public var id: String
    public var parentID: String?
    /// NFC로 정규화된 표시 이름입니다.
    public var name: String
    public var isDirectory: Bool
    public var size: Int64
    public var modifiedAt: Date?
    /// 내용이 바뀌었는지 가리는 값입니다(Drive의 MD5). 모르면 `nil`입니다.
    public var contentTag: String?

    public init(
        id: String,
        parentID: String?,
        name: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date? = nil,
        contentTag: String? = nil
    ) {
        self.id = id
        self.parentID = parentID
        self.name = name.precomposedStringWithCanonicalMapping
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.contentTag = contentTag
    }
}

/// 파일 앱에서 새로 만들 항목입니다.
public struct VaultFileProviderNewItem: Equatable, Sendable {
    public var name: String
    public var parentID: String?
    public var isDirectory: Bool
    /// 파일 내용입니다. 시스템이 내용 없이 다시 등록하는 파일이면 `nil`입니다.
    public var contents: URL?
    /// 시스템이 보관함에 이미 있을 수 있다고 알려 준 항목인지입니다.
    public var mayAlreadyExist: Bool

    public init(
        name: String,
        parentID: String?,
        isDirectory: Bool,
        contents: URL? = nil,
        mayAlreadyExist: Bool = false
    ) {
        self.name = name.precomposedStringWithCanonicalMapping
        self.parentID = parentID
        self.isDirectory = isDirectory
        self.contents = contents
        self.mayAlreadyExist = mayAlreadyExist
    }
}

/// 기준점 뒤로 바뀐 항목입니다.
public struct VaultFileProviderChanges: Equatable, Sendable {
    public var updated: [VaultFileProviderItemModel] = []
    /// 지웠거나 보관함 밖으로 나간 항목입니다.
    public var deletedIDs: [String] = []
    public var nextToken: String
    public var hasMore: Bool

    public init(nextToken: String, hasMore: Bool) {
        self.nextToken = nextToken
        self.hasMore = hasMore
    }
}

/// 파일 프로바이더 오류입니다. 설명에 Drive ID·이름을 담지 않습니다.
public enum VaultFileProviderError: Error, Equatable, LocalizedError {
    case vaultFolderNotFound
    case undecryptableName
    /// 같은 폴더에 같은 이름의 항목이 있습니다.
    case nameCollision(existing: VaultFileProviderItemModel)
    /// 변경 기준점이 오래돼 처음부터 다시 나열해야 합니다.
    case changesExpired

    public var errorDescription: String? {
        switch self {
        case .vaultFolderNotFound:
            "보관함 폴더를 찾지 못했어요. CloudVault 앱에서 보관함 연결을 확인해 주세요."
        case .undecryptableName:
            "보관함 항목 이름을 해석하지 못했어요. CloudVault 앱에서 확인해 주세요."
        case .nameCollision:
            "같은 이름의 항목이 이미 있어요."
        case .changesExpired:
            "보관함 목록을 처음부터 다시 불러와야 해요."
        }
    }
}

/// 파일 프로바이더 어댑터가 코어에 요구하는 연산입니다.
/// `parentID`가 `nil`이면 보관함 루트를 뜻합니다.
public protocol VaultFileProviding: Sendable {
    func children(of parentID: String?) async throws -> [VaultFileProviderItemModel]
    func item(id: String) async throws -> VaultFileProviderItemModel
    /// 지금까지의 변경을 가리키는 기준점입니다.
    func changesToken() async throws -> String
    func changes(after token: String) async throws -> VaultFileProviderChanges
    /// 새 항목을 만듭니다. 이름이 겹치면 `nameCollision`을 던지고, 이미 지워진 항목이면 `nil`입니다.
    func create(
        _ item: VaultFileProviderNewItem,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VaultFileProviderItemModel?
    /// 다 올린 뒤에만 내용을 바꾸고, 옛 내용은 휴지통에 남깁니다. 실패하면 옛 파일이 그대로입니다.
    func replaceContents(
        id: String,
        with contents: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VaultFileProviderItemModel
    func download(
        id: String,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VaultFileProviderItemModel
    func move(
        id: String,
        toParentID: String?,
        newName: String?
    ) async throws -> VaultFileProviderItemModel
    func delete(id: String) async throws
}

/// 익스텐션 메모리 상한을 지키기 위한 파일 프로바이더 예산입니다.
public enum FileProviderMemoryBudget {
    /// 한 번의 열거에서 반환할 최대 항목 수입니다.
    public static let maxEnumerationPageSize = 200
    /// 한 번에 주고받을 바이트 수입니다. 파일 크기와 상관없이 이만큼씩만 메모리에 올립니다.
    /// Drive가 요구하는 256KiB의 배수여야 합니다.
    public static let transferUnitBytes = 2 * 1_024 * 1_024
}
