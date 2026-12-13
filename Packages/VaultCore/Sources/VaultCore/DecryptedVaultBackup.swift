import DriveClient
import Foundation
import VaultCrypto

/// 전체 복호화 백업 대상 항목 하나입니다.
///
/// `id`는 Drive 파일 ID 같은 불투명 참조일 수 있어 UI·로그·매니페스트에
/// 남기지 않습니다. `relativePath`는 보관함 루트 기준 평문 경로이며
/// 세그먼트마다 Unicode NFC로 정규화됩니다.
public struct DecryptedBackupEntry: Equatable, Identifiable, Sendable {
    public var id: String
    public var relativePath: String
    public var isDirectory: Bool
    /// 평문 기준 바이트 수입니다. 폴더는 0입니다.
    public var plainBytes: Int64
    /// 암호문 바이트 수입니다. 모르면 원본 제공자가 조회합니다.
    public var cipherBytes: Int64?
    public var modifiedAt: Date?

    public init(
        id: String,
        relativePath: String,
        isDirectory: Bool,
        plainBytes: Int64 = 0,
        cipherBytes: Int64? = nil,
        modifiedAt: Date? = nil
    ) {
        self.id = id
        self.relativePath = Self.normalizedRelativePath(relativePath)
        self.isDirectory = isDirectory
        self.plainBytes = isDirectory ? 0 : max(0, plainBytes)
        self.cipherBytes = cipherBytes
        self.modifiedAt = modifiedAt
    }

    /// 탐색기 항목에서 만듭니다. `item.size`를 평문 크기로 봅니다.
    public init(item: VaultBrowserItem, cipherBytes: Int64? = nil) {
        self.init(
            id: item.id,
            relativePath: item.path,
            isDirectory: item.isDirectory,
            plainBytes: item.size,
            cipherBytes: cipherBytes,
            modifiedAt: item.modifiedAt
        )
    }

    public var name: String {
        relativePath.split(separator: "/").last.map(String.init) ?? relativePath
    }

    /// 선행 슬래시를 떼고 세그먼트마다 NFC로 정규화합니다.
    static func normalizedRelativePath(_ path: String) -> String {
        let normalizer = VaultNameNormalizer()
        return path.split(separator: "/", omittingEmptySubsequences: true)
            .map { normalizer.normalizedName(String($0)) }
            .joined(separator: "/")
    }

    /// 목적지 밖으로 빠져나가는 경로인지 검사합니다.
    var hasSafeRelativePath: Bool {
        guard !relativePath.isEmpty else {
            return false
        }
        return relativePath.split(separator: "/").allSatisfy { segment in
            segment != "." && segment != ".." && !segment.contains("\0")
        }
    }
}

/// 전체 복호화 백업 오류입니다. 식별자·경로 원본을 담지 않는 한국어 문구입니다.
public enum DecryptedBackupError: Error, Equatable, Sendable, LocalizedError {
    case emptyPlan
    case unsafePath
    case duplicatePath
    case destinationNotDirectory
    case destinationAccessDenied
    case insufficientFreeSpace(neededBytes: Int64, availableBytes: Int64)
    case sourceSizeUnavailable
    case alreadyRunning

    public var errorDescription: String? {
        switch self {
        case .emptyPlan:
            "백업할 항목이 없어요."
        case .unsafePath:
            "백업할 수 없는 경로가 포함되어 있어 중단했어요."
        case .duplicatePath:
            "같은 경로의 항목이 중복되어 백업을 중단했어요."
        case .destinationNotDirectory:
            "백업 대상이 폴더가 아니에요. 폴더를 다시 골라 주세요."
        case .destinationAccessDenied:
            "백업 대상 폴더에 접근할 수 없어요. 폴더를 다시 골라 주세요."
        case .insufficientFreeSpace:
            "백업 대상의 여유 공간이 부족해요. 공간을 확보한 뒤 다시 시도해 주세요."
        case .sourceSizeUnavailable:
            "파일 크기를 확인할 수 없어 백업을 중단했어요."
        case .alreadyRunning:
            "이미 전체 복호화 백업이 진행 중이에요."
        }
    }
}

/// 전체 복호화 백업의 실행 계획입니다.
public struct DecryptedVaultBackupPlan: Equatable, Sendable {
    /// 폴더가 파일보다 먼저 오도록 정렬된 항목입니다.
    public var entries: [DecryptedBackupEntry]
    public var fileCount: Int
    public var directoryCount: Int
    public var totalPlainBytes: Int64

    /// 기존 규모 요약(`DecryptedBackupPlan`)으로 바꿉니다.
    public var summary: DecryptedBackupPlan {
        DecryptedBackupPlan(fileCount: fileCount, totalBytes: totalPlainBytes)
    }

    /// 항목 목록을 검증해 계획을 만듭니다.
    ///
    /// NFC + 대소문자 무시 기준으로 같은 경로가 중복되면 중단합니다.
    /// 대소문자만 다른 이름이 한 폴더에 공존하는 보관함은 대소문자를
    /// 구분하지 않는 외장 파일 시스템에서 충돌하므로, 조용히 덮어쓰지
    /// 않고 사용자에게 알리는 쪽을 택했습니다.
    public static func make(entries: [DecryptedBackupEntry]) throws -> DecryptedVaultBackupPlan {
        guard !entries.isEmpty else {
            throw DecryptedBackupError.emptyPlan
        }
        var seenKeys = Set<String>()
        for entry in entries {
            guard entry.hasSafeRelativePath else {
                throw DecryptedBackupError.unsafePath
            }
            let key = VaultNameValidator.nameKey(entry.relativePath)
            guard seenKeys.insert(key).inserted else {
                throw DecryptedBackupError.duplicatePath
            }
        }
        let sorted = entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.relativePath < rhs.relativePath
        }
        let files = sorted.filter { !$0.isDirectory }
        return DecryptedVaultBackupPlan(
            entries: sorted,
            fileCount: files.count,
            directoryCount: sorted.count - files.count,
            totalPlainBytes: files.reduce(Int64(0)) { $0 + $1.plainBytes }
        )
    }
}

/// 보관함 전체 항목을 열거하는 경계입니다.
///
/// 이름 색인(`VaultNameIndex.descendants`)이나 Drive 재귀 조회 중
/// 앱이 가진 경로를 이 경계로 주입하세요. 실제 Drive 호출은 여기서만 일어납니다.
public protocol DecryptedBackupListingProviding: Sendable {
    func allBackupEntries() async throws -> [DecryptedBackupEntry]
}

/// 고정 항목 목록을 돌려주는 열거 제공자입니다. 테스트·미리보기용입니다.
public struct StaticDecryptedBackupListing: DecryptedBackupListingProviding {
    public var entries: [DecryptedBackupEntry]

    public init(entries: [DecryptedBackupEntry]) {
        self.entries = entries
    }

    public init(items: [VaultBrowserItem]) {
        entries = items.map { DecryptedBackupEntry(item: $0) }
    }

    public func allBackupEntries() async throws -> [DecryptedBackupEntry] {
        entries
    }
}

/// 복호화할 암호문 원본입니다.
public struct DecryptedBackupCipherSource: Sendable {
    public var source: any TransferChunkSource
    /// 헤더를 포함한 전체 암호문 바이트 수입니다.
    public var cipherBytes: Int64

    public init(source: any TransferChunkSource, cipherBytes: Int64) {
        self.source = source
        self.cipherBytes = cipherBytes
    }
}

/// 항목별 암호문 원본 제공 경계입니다. 실제 Drive 호출은 이 경계 뒤에 숨깁니다.
public protocol DecryptedBackupCipherSourceProviding: Sendable {
    func cipherSource(for entry: DecryptedBackupEntry) async throws -> DecryptedBackupCipherSource
}

/// Drive Range 다운로드 기반 암호문 원본 제공자입니다.
public struct DriveDecryptedBackupCipherSourceProvider: DecryptedBackupCipherSourceProviding {
    public let client: DriveClient

    public init(client: DriveClient) {
        self.client = client
    }

    public func cipherSource(
        for entry: DecryptedBackupEntry
    ) async throws -> DecryptedBackupCipherSource {
        let cipherBytes: Int64
        if let known = entry.cipherBytes {
            cipherBytes = known
        } else if let size = try await client.fileMetadata(id: entry.id).size {
            cipherBytes = size
        } else {
            throw DecryptedBackupError.sourceSizeUnavailable
        }
        return DecryptedBackupCipherSource(
            source: DriveChunkSource(client: client, fileID: entry.id, totalBytes: cipherBytes),
            cipherBytes: cipherBytes
        )
    }
}

/// 전체 복호화 백업 진행 상태입니다.
public struct DecryptedBackupProgress: Equatable, Sendable {
    public var completedFileCount: Int
    public var totalFileCount: Int
    /// 처리(완료·건너뜀·실패)를 마친 평문 바이트입니다.
    public var completedBytes: Int64
    public var totalBytes: Int64
    /// 지금 처리 중인 항목의 상대 경로입니다. 끝나면 `nil`입니다.
    public var currentRelativePath: String?

    public init(
        completedFileCount: Int,
        totalFileCount: Int,
        completedBytes: Int64,
        totalBytes: Int64,
        currentRelativePath: String?
    ) {
        self.completedFileCount = completedFileCount
        self.totalFileCount = totalFileCount
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.currentRelativePath = currentRelativePath
    }

    /// 0...1 진행률입니다. 전체 용량이 0이면 파일 수 기준으로 계산합니다.
    public var fraction: Double {
        if totalBytes > 0 {
            return min(1, max(0, Double(completedBytes) / Double(totalBytes)))
        }
        guard totalFileCount > 0 else {
            return 1
        }
        return min(1, Double(completedFileCount) / Double(totalFileCount))
    }
}

/// 백업에 실패한 파일 하나입니다. 경로는 평문 상대 경로만 담습니다.
public struct DecryptedBackupFailure: Codable, Equatable, Sendable {
    public var relativePath: String
    public var message: String

    public init(relativePath: String, message: String) {
        self.relativePath = relativePath
        self.message = message
    }
}

/// 전체 복호화 백업 실행 결과입니다.
public struct DecryptedBackupResult: Equatable, Sendable {
    public var writtenFileCount: Int
    public var skippedFileCount: Int
    public var directoryCount: Int
    public var writtenBytes: Int64
    public var failures: [DecryptedBackupFailure]
    public var wasCancelled: Bool
    /// 목적지에 쓴 매니페스트 파일의 상대 경로입니다.
    public var manifestRelativePath: String?

    public init(
        writtenFileCount: Int = 0,
        skippedFileCount: Int = 0,
        directoryCount: Int = 0,
        writtenBytes: Int64 = 0,
        failures: [DecryptedBackupFailure] = [],
        wasCancelled: Bool = false,
        manifestRelativePath: String? = nil
    ) {
        self.writtenFileCount = writtenFileCount
        self.skippedFileCount = skippedFileCount
        self.directoryCount = directoryCount
        self.writtenBytes = writtenBytes
        self.failures = failures
        self.wasCancelled = wasCancelled
        self.manifestRelativePath = manifestRelativePath
    }

    /// 취소·실패 없이 전부 백업됐는지 여부입니다.
    public var isComplete: Bool {
        !wasCancelled && failures.isEmpty
    }

    public var koreanSummary: String {
        if wasCancelled {
            return "백업을 취소했어요. 파일 \(writtenFileCount)개까지 복사됐어요."
        }
        if failures.isEmpty {
            return "전체 복호화 백업이 끝났어요. 파일 \(writtenFileCount)개를 복사했어요."
        }
        return "백업이 끝났지만 파일 \(failures.count)개를 복사하지 못했어요."
    }
}
