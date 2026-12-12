import DriveClient
import Foundation
import VaultCrypto

/// Keychain 같은 Apple 전용 비밀 저장소는 어댑터가 구현합니다.
public protocol SecretStoring: Sendable {
    func secret(forKey key: String) async throws -> String?
    func setSecret(_ secret: String?, forKey key: String) async throws
}

public enum VaultCoreModule {
    public static let appGroupIdentifier = "group.local.cloudvault"
    public static let maximumFavoriteFolders = 500
    public static let maximumFavoriteItems = 5_000
    public static let maximumFavoriteDepth = 8
    public static let maximumFavoriteFolderNameLength = 60
    public static let defaultVaultFolderName = "vault"
}

/// 탐색기, 검색, 전송 계층이 공유하는 최소 항목 표현입니다.
public struct VaultItemSummary: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let isDirectory: Bool
    public let size: Int64

    public init(id: String, name: String, isDirectory: Bool, size: Int64) {
        self.id = id
        self.name = VaultNameNormalizer().normalizedName(name)
        self.isDirectory = isDirectory
        self.size = size
    }
}
