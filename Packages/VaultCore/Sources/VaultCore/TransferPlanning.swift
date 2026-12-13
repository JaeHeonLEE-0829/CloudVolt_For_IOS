import Foundation
import VaultCrypto

/// 전송 계획 단계에서 쓰는 파일 설명자입니다.
public struct TransferFileDescriptor: Equatable, Sendable {
    /// NFC로 정규화된 이름입니다.
    public var name: String
    /// 루트 기준 상대 경로입니다. NFC로 정규화됩니다.
    public var relativePath: String
    public var isDirectory: Bool
    /// 평문 기준 크기입니다.
    public var size: Int64
    public var modifiedAt: Date?
    public var md5Checksum: String?

    public init(
        name: String,
        relativePath: String? = nil,
        isDirectory: Bool = false,
        size: Int64 = 0,
        modifiedAt: Date? = nil,
        md5Checksum: String? = nil
    ) {
        let normalizer = VaultNameNormalizer()
        self.name = normalizer.normalizedName(name)
        self.relativePath = normalizer.normalizedName(relativePath ?? name)
        self.isDirectory = isDirectory
        self.size = max(0, size)
        self.modifiedAt = modifiedAt
        self.md5Checksum = md5Checksum
    }
}

/// 원본과 대상 파일의 비교 결과입니다.
public enum TransferComparison: Equatable, Sendable {
    case identical
    case dateOnlyDifferent
    case different
}

/// 파일 비교 순수 로직입니다.
public enum TransferCompare {
    public static func compare(
        source: TransferFileDescriptor,
        target: TransferFileDescriptor
    ) -> TransferComparison {
        guard source.size == target.size else {
            return .different
        }
        if let sourceMD5 = source.md5Checksum, let targetMD5 = target.md5Checksum {
            return sourceMD5.lowercased() == targetMD5.lowercased() ? .identical : .different
        }
        if let sourceDate = source.modifiedAt, let targetDate = target.modifiedAt, sourceDate != targetDate {
            return .dateOnlyDifferent
        }
        return .identical
    }
}

/// 전송 계획 항목 하나입니다.
public struct TransferPlanEntry: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// 지정한 대상 이름으로 전송합니다.
        case transfer(destinationName: String)
        /// 건너뜁니다. 이유는 한국어 안내 문구입니다.
        case skip(reason: String)
        /// 충돌 처리 방법을 사용자에게 물어야 합니다.
        case askConflict
        /// 수정일만 다른 파일의 처리 방법을 사용자에게 물어야 합니다.
        case askDateOnly
        /// 대상 폴더를 만듭니다. 빈 폴더도 유지됩니다.
        case createFolder
    }

    public var descriptor: TransferFileDescriptor
    public var action: Action

    public init(descriptor: TransferFileDescriptor, action: Action) {
        self.descriptor = descriptor
        self.action = action
    }
}

/// 원본 목록과 대상 목록을 대조해 전송 계획을 세우는 순수 로직입니다.
public enum TransferPlanner {
    public static func plan(
        source: [TransferFileDescriptor],
        target: [TransferFileDescriptor],
        conflictPolicy: TransferConflictPolicy?,
        dateOnlyPolicy: TransferDateOnlyPolicy
    ) -> [TransferPlanEntry] {
        let targetByKey = Dictionary(
            target.map { (pathKey($0.relativePath), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var reservedNamesByParent: [String: [String]] = [:]
        for entry in target {
            reservedNamesByParent[parentKey(of: entry.relativePath), default: []].append(entry.name)
        }
        return source.map { descriptor in
            let action = action(
                for: descriptor,
                target: targetByKey[pathKey(descriptor.relativePath)],
                conflictPolicy: conflictPolicy,
                dateOnlyPolicy: dateOnlyPolicy,
                reservedNames: reservedNamesByParent[parentKey(of: descriptor.relativePath)] ?? []
            )
            if case let .transfer(destinationName) = action {
                reservedNamesByParent[parentKey(of: descriptor.relativePath), default: []].append(destinationName)
            }
            return TransferPlanEntry(descriptor: descriptor, action: action)
        }
    }

    private static func action(
        for descriptor: TransferFileDescriptor,
        target: TransferFileDescriptor?,
        conflictPolicy: TransferConflictPolicy?,
        dateOnlyPolicy: TransferDateOnlyPolicy,
        reservedNames: [String]
    ) -> TransferPlanEntry.Action {
        if descriptor.isDirectory {
            return .createFolder
        }
        guard let target, !target.isDirectory else {
            return .transfer(destinationName: descriptor.name)
        }
        switch TransferCompare.compare(source: descriptor, target: target) {
        case .identical:
            return .skip(reason: "이미 같은 파일이 있어 건너뜁니다.")
        case .dateOnlyDifferent:
            return dateOnlyAction(
                descriptor: descriptor,
                target: target,
                policy: dateOnlyPolicy,
                conflictPolicy: conflictPolicy,
                reservedNames: reservedNames
            )
        case .different:
            return conflictAction(
                descriptor: descriptor,
                policy: conflictPolicy,
                reservedNames: reservedNames
            )
        }
    }

    private static func dateOnlyAction(
        descriptor: TransferFileDescriptor,
        target: TransferFileDescriptor,
        policy: TransferDateOnlyPolicy,
        conflictPolicy: TransferConflictPolicy?,
        reservedNames: [String]
    ) -> TransferPlanEntry.Action {
        switch policy {
        case .same:
            return .skip(reason: "수정일만 달라 같은 파일로 보고 건너뜁니다.")
        case .ask:
            return .askDateOnly
        case .compare:
            // 양쪽 MD5가 있으면 compare 단계에서 이미 identical/different로 갈립니다.
            // 한쪽이라도 없으면 내용을 확정할 수 없어 사용자에게 묻습니다.
            guard descriptor.md5Checksum != nil, target.md5Checksum != nil else {
                return .askDateOnly
            }
            return conflictAction(descriptor: descriptor, policy: conflictPolicy, reservedNames: reservedNames)
        }
    }

    private static func conflictAction(
        descriptor: TransferFileDescriptor,
        policy: TransferConflictPolicy?,
        reservedNames: [String]
    ) -> TransferPlanEntry.Action {
        switch policy {
        case .none:
            .askConflict
        case .skip:
            .skip(reason: "같은 이름의 파일이 있어 건너뜁니다.")
        case .replace:
            .transfer(destinationName: descriptor.name)
        case .keepBoth:
            .transfer(
                destinationName: MoveConflictPlanner.uniqueName(
                    for: descriptor.name,
                    existingNames: reservedNames
                )
            )
        }
    }

    /// 상대 경로 비교 키입니다. NFC + 대소문자 무시입니다.
    private static func pathKey(_ relativePath: String) -> String {
        VaultNameValidator.nameKey(relativePath)
    }

    private static func parentKey(of relativePath: String) -> String {
        let components = relativePath.split(separator: "/")
        guard components.count > 1 else {
            return ""
        }
        return pathKey(components.dropLast().joined(separator: "/"))
    }
}

/// 전송 원본 트리 노드입니다.
public struct TransferSourceNode: Equatable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var size: Int64
    public var modifiedAt: Date?
    public var md5Checksum: String?
    public var children: [TransferSourceNode]

    public init(
        name: String,
        isDirectory: Bool = false,
        size: Int64 = 0,
        modifiedAt: Date? = nil,
        md5Checksum: String? = nil,
        children: [TransferSourceNode] = []
    ) {
        self.name = VaultNameNormalizer().normalizedName(name)
        self.isDirectory = isDirectory
        self.size = max(0, size)
        self.modifiedAt = modifiedAt
        self.md5Checksum = md5Checksum
        self.children = children
    }
}

/// 원본 트리를 상대 경로 목록으로 펼칩니다. 빈 폴더도 포함됩니다.
public enum TransferTreeFlattener {
    public static func flatten(_ nodes: [TransferSourceNode]) -> [TransferFileDescriptor] {
        nodes.flatMap { flatten($0, parentPath: "") }
    }

    private static func flatten(_ node: TransferSourceNode, parentPath: String) -> [TransferFileDescriptor] {
        let normalizer = VaultNameNormalizer()
        let name = normalizer.normalizedName(node.name)
        let relativePath = parentPath.isEmpty ? name : parentPath + "/" + name
        let descriptor = TransferFileDescriptor(
            name: name,
            relativePath: relativePath,
            isDirectory: node.isDirectory,
            size: node.size,
            modifiedAt: node.modifiedAt,
            md5Checksum: node.md5Checksum
        )
        return [descriptor] + node.children.flatMap { flatten($0, parentPath: relativePath) }
    }
}

/// 전송 관련 사용자 설정입니다.
public struct TransferSettings: Codable, Equatable, Sendable {
    /// 마지막 업로드 폴더를 기억할지 여부입니다.
    public var rememberUploadPlace: Bool
    public var lastUploadFolderPath: String?
    public var defaultDownloadFolderPath: String?
    public var perfLevel: TransferPerfLevel
    /// 업로드 상한(MB/s, 1MB = 1024×1024바이트)입니다. `nil`이면 무제한입니다.
    public var uploadLimitMegabytesPerSecond: Double?
    /// 다운로드 상한(MB/s, 1MB = 1024×1024바이트)입니다. `nil`이면 무제한입니다.
    public var downloadLimitMegabytesPerSecond: Double?

    public init(
        rememberUploadPlace: Bool = true,
        lastUploadFolderPath: String? = nil,
        defaultDownloadFolderPath: String? = nil,
        perfLevel: TransferPerfLevel = .normal,
        uploadLimitMegabytesPerSecond: Double? = nil,
        downloadLimitMegabytesPerSecond: Double? = nil
    ) {
        self.rememberUploadPlace = rememberUploadPlace
        self.lastUploadFolderPath = lastUploadFolderPath
        self.defaultDownloadFolderPath = defaultDownloadFolderPath
        self.perfLevel = perfLevel
        self.uploadLimitMegabytesPerSecond = uploadLimitMegabytesPerSecond
        self.downloadLimitMegabytesPerSecond = downloadLimitMegabytesPerSecond
    }

    /// 기억 설정이 켜져 있을 때만 마지막 업로드 폴더를 기록합니다.
    public mutating func recordUploadFolder(path: String) {
        guard rememberUploadPlace else {
            return
        }
        lastUploadFolderPath = path
    }

    public var uploadLimitBytesPerSecond: Int64? {
        Self.bytesPerSecond(fromMegabytesPerSecond: uploadLimitMegabytesPerSecond)
    }

    public var downloadLimitBytesPerSecond: Int64? {
        Self.bytesPerSecond(fromMegabytesPerSecond: downloadLimitMegabytesPerSecond)
    }

    private static func bytesPerSecond(fromMegabytesPerSecond value: Double?) -> Int64? {
        guard let value, value > 0 else {
            return nil
        }
        return Int64(value * 1_024 * 1_024)
    }
}
