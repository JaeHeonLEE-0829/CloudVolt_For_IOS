import DriveClient
@preconcurrency import FileProvider
import Foundation
import UniformTypeIdentifiers
import VaultCore
import VaultCrypto

/// 코어 식별자(`FileProviderIdentifier`)와 시스템 식별자 사이의 변환입니다.
///
/// 루트·작업 집합은 시스템 상수에, 일반 항목은 원문(rawValue)에 대응합니다.
/// 원문에는 Drive ID가 섞일 수 있으므로 로그·오류 메시지에 남기지 마세요.
enum FileProviderIdentifierMapping {
    static func coreIdentifier(
        from identifier: NSFileProviderItemIdentifier
    ) -> FileProviderIdentifier {
        switch identifier {
        case .rootContainer:
            .root
        case .workingSet:
            .workingSet
        default:
            FileProviderIdentifier(rawValue: identifier.rawValue)
        }
    }

    static func systemIdentifier(
        from identifier: FileProviderIdentifier
    ) -> NSFileProviderItemIdentifier {
        switch identifier {
        case .root:
            .rootContainer
        case .workingSet:
            .workingSet
        case let .item(id):
            NSFileProviderItemIdentifier(id)
        }
    }
}

/// 한국어 오류를 만드는 도우미입니다. 원본 오류의 식별자는 노출하지 않습니다.
enum FileProviderKoreanError {
    static let domain = "local.cloudvault.fileprovider"

    static func make(code: Int, message: String) -> NSError {
        NSError(
            domain: domain,
            code: code,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    /// 제공자 오류를 시스템 오류로 바꿉니다.
    static func map(_ error: Error) -> Error {
        if error is NSFileProviderError {
            return error
        }
        if let nsError = error as NSError?, nsError.domain == domain {
            return error
        }
        if let vaultError = error as? VaultFileProviderError, let mapped = systemError(for: vaultError) {
            return mapped
        }
        if error is CancellationError {
            return CocoaError(.userCancelled)
        }
        // 시스템이 알맞게 다시 시도하거나 안내하도록 원인을 구분합니다.
        if error is FileProviderTokenError {
            return NSFileProviderError(.notAuthenticated)
        }
        if error is URLError {
            return NSFileProviderError(.serverUnreachable)
        }
        if let driveError = error as? DriveError, let mapped = systemError(for: driveError) {
            return mapped
        }
        return make(
            code: 2,
            message: "보관함을 불러오지 못했어요. CloudVault 앱에서 로그인 상태를 확인해 주세요."
        )
    }

    private static func systemError(for error: VaultFileProviderError) -> Error? {
        switch error {
        case let .nameCollision(existing):
            // 시스템이 둘 중 하나의 이름을 바꿔 다시 요청합니다.
            NSError.fileProviderErrorForCollision(with: VaultFileProviderItem(model: existing))
        case .changesExpired:
            NSFileProviderError(.syncAnchorExpired)
        case .vaultFolderNotFound, .undecryptableName:
            nil
        }
    }

    private static func systemError(for error: DriveError) -> NSFileProviderError? {
        switch error {
        case .unauthorized:
            NSFileProviderError(.notAuthenticated)
        case .notFound:
            NSFileProviderError(.noSuchItem)
        case .storageQuotaExceeded:
            NSFileProviderError(.insufficientQuota)
        default:
            error.isRetryable ? NSFileProviderError(.serverUnreachable) : nil
        }
    }
}

/// 코어 항목 모델(`VaultFileProviderItemModel`)의 `NSFileProviderItem` 구현입니다.
///
/// 파일명은 항상 Unicode NFC로 정규화해 돌려줍니다(APFS NFD 반환 대비).
final class VaultFileProviderItem: NSObject, NSFileProviderItem {
    private let model: VaultFileProviderItemModel

    init(model: VaultFileProviderItemModel) {
        self.model = model
        super.init()
    }

    /// 루트 컨테이너 항목입니다.
    static var root: VaultFileProviderItem {
        VaultFileProviderItem(
            model: VaultFileProviderItemModel(
                id: FileProviderIdentifier.root.rawValue,
                parentID: nil,
                name: "CloudVault",
                isDirectory: true,
                size: 0,
                modifiedAt: nil
            )
        )
    }

    var itemIdentifier: NSFileProviderItemIdentifier {
        FileProviderIdentifierMapping.systemIdentifier(
            from: FileProviderIdentifier(rawValue: model.id)
        )
    }

    var parentItemIdentifier: NSFileProviderItemIdentifier {
        guard let parentID = model.parentID else { return .rootContainer }
        return FileProviderIdentifierMapping.systemIdentifier(
            from: FileProviderIdentifier(rawValue: parentID)
        )
    }

    var filename: String {
        model.name.precomposedStringWithCanonicalMapping
    }

    var contentType: UTType {
        if model.isDirectory {
            return .folder
        }
        let pathExtension = (filename as NSString).pathExtension
        guard !pathExtension.isEmpty else { return .data }
        return UTType(filenameExtension: pathExtension) ?? .data
    }

    var documentSize: NSNumber? {
        model.isDirectory ? nil : NSNumber(value: max(model.size, 0))
    }

    var creationDate: Date? {
        // 코어 모델은 수정 시각만 제공합니다.
        nil
    }

    /// 시스템은 이 값이 달라졌을 때만 내용을 다시 받거나 이름·폴더를 고칩니다.
    var itemVersion: NSFileProviderItemVersion {
        let modified = model.modifiedAt.map { String($0.timeIntervalSince1970) } ?? ""
        let content = model.isDirectory ? "folder" : model.contentTag ?? "\(modified)-\(model.size)"
        let metadata = [model.name, model.parentID ?? "", modified, String(model.size)].joined(separator: "\n")
        return NSFileProviderItemVersion(
            contentVersion: Data(content.utf8),
            metadataVersion: Data(SHA256Digest.hexDigest(of: Data(metadata.utf8)).utf8)
        )
    }

    var contentModificationDate: Date? {
        model.modifiedAt
    }

    var isDownloaded: Bool {
        // 폴더는 항상 열거 가능하고, 파일은 열 때 복호화 다운로드합니다.
        model.isDirectory
    }

    var isDownloading: Bool {
        false
    }

    var isUploaded: Bool {
        true
    }

    var isUploading: Bool {
        false
    }

    var capabilities: NSFileProviderItemCapabilities {
        if itemIdentifier == .rootContainer {
            // 보관함 폴더 자체는 지우거나 옮길 수 없습니다.
            return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems]
        }
        if model.isDirectory {
            return [
                .allowsReading,
                .allowsContentEnumerating,
                .allowsAddingSubItems,
                .allowsDeleting,
                .allowsRenaming,
                .allowsReparenting,
            ]
        }
        return [
            .allowsReading,
            .allowsWriting,
            .allowsDeleting,
            .allowsRenaming,
            .allowsReparenting,
        ]
    }
}
