import Foundation
import VaultCore

/// 압축 해제 라이브러리 연동은 M7에서 추가하고, M0에서는 안전 경계만 고정합니다.
public enum ArchiveFormat: String, CaseIterable, Equatable, Sendable {
    case zip
    case sevenZip = "7z"
    case rar
    case tar
    case gzip = "gz"
    case bzip2 = "bz2"
    case xz
}

public struct ArchivePathSafetyValidator: Sendable {
    public init() {}

    public func isSafeRelativePath(_ path: String) -> Bool {
        let normalized = path.precomposedStringWithCanonicalMapping
        guard !normalized.isEmpty, !normalized.hasPrefix("/") else {
            return false
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { component in
            !component.isEmpty && component != "." && component != ".."
        }
    }
}

public enum VaultArchiveModule {
    public static let appGroupIdentifier = VaultCoreModule.appGroupIdentifier
    public static let maximumSavedPasswordCount = 50
}
