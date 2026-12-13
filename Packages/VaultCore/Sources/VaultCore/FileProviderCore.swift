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

    public init(
        id: String,
        parentID: String?,
        name: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date? = nil
    ) {
        self.id = id
        self.parentID = parentID
        self.name = name.precomposedStringWithCanonicalMapping
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

/// 파일 프로바이더 어댑터가 코어에 요구하는 연산입니다.
/// `parentID`가 `nil`이면 보관함 루트를 뜻합니다.
public protocol VaultFileProviding: Sendable {
    func children(of parentID: String?) async throws -> [VaultFileProviderItemModel]
    func item(id: String) async throws -> VaultFileProviderItemModel
    func downloadData(id: String) async throws -> Data
    func uploadData(
        _ data: Data,
        name: String,
        parentID: String?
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
    /// 메모리에 올려둘 수 있는 다운로드 본문의 최대 바이트 수입니다.
    public static let maxInMemoryDownloadBytes = 8_000_000
}
