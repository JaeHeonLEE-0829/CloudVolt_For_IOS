// swiftlint:disable file_length cyclomatic_complexity function_body_length opening_brace
import Foundation
import VaultCrypto

/// 압축 파일 안 파일명 인코딩 해석 방식입니다.
///
/// 실제 디코딩(CP949/Shift_JIS 바이트 변환)은 Tier 2 어댑터가 수행하고,
/// 코어는 선택값과 표시 이름만 보관합니다.
public enum ArchiveNameEncoding: String, Codable, CaseIterable, Sendable {
    case auto
    case cp949
    case shiftJIS
    case utf8

    public var koreanTitle: String {
        switch self {
        case .auto: "자동 감지"
        case .cp949:
            "한국어 (CP949)"
        case .shiftJIS: "일본어 (Shift_JIS)"
        case .utf8:
            "UTF-8"
        }
    }
}

/// 해제 결과를 감싸는 폴더 방식입니다.
public enum ArchiveWrapMode: Codable, Equatable, Hashable, Sendable {
    /// 단일 루트 폴더면 감싸지 않고, 아니면 압축파일명 폴더로 감쌉니다.
    case auto
    /// 지정한 이름의 폴더로 감쌉니다. 이름은 계획 단계에서 검증됩니다.
    case custom(String)
    /// 감싸지 않고 그대로 풉니다.
    case none

    public var koreanTitle: String {
        switch self {
        case .auto: "자동"
        case .custom: "폴더 지정"
        case .none: "감싸지 않기"
        }
    }
}

/// 업로드가 끝난 뒤 원본 압축 파일을 어떻게 할지입니다.
public enum ArchiveOriginalDisposition: String, Codable, CaseIterable, Sendable {
    case keep
    case trashAfterUpload

    public var koreanTitle: String {
        switch self {
        case .keep: "원본 유지"
        case .trashAfterUpload: "업로드 후 휴지통으로"
        }
    }
}

/// 원본 처리 실행 결정입니다.
public enum ArchiveOriginalDispositionDecision: String, Codable, Sendable {
    /// 원본을 그대로 둡니다.
    case kept
    /// 원본을 휴지통으로 옮겨도 됩니다.
    case moveToTrash

    public var koreanTitle: String {
        switch self {
        case .kept: "원본 유지"
        case .moveToTrash: "휴지통으로 이동 가능"
        }
    }
}

/// 압축 해제 작업 단계입니다.
public enum ArchiveExtractPhase: String, Codable, CaseIterable, Sendable {
    case receive
    case check
    case password
    case extract
    case tidy
    case upload
    case done
    case failed

    public var koreanTitle: String {
        switch self {
        case .receive: "받는 중"
        case .check: "확인 중"
        case .password: "암호"
        case .extract: "푸는 중"
        case .tidy: "정리"
        case .upload: "올리는 중"
        case .done: "완료"
        case .failed: "실패"
        }
    }
}

/// 압축 파일 안 항목 하나의 요약입니다. 경로는 NFC로 정규화됩니다.
public struct ArchiveEntrySummary: Codable, Equatable, Sendable {
    public var path: String
    public var isDirectory: Bool
    public var uncompressedSize: Int64
    public var compressedSize: Int64
    public var isSymlink: Bool
    public var isEncrypted: Bool

    public init(
        path: String,
        isDirectory: Bool = false,
        uncompressedSize: Int64 = 0,
        compressedSize: Int64 = 0,
        isSymlink: Bool = false,
        isEncrypted: Bool = false
    ) {
        self.path = VaultNameNormalizer().normalizedName(path)
        self.isDirectory = isDirectory
        self.uncompressedSize = uncompressedSize
        self.compressedSize = compressedSize
        self.isSymlink = isSymlink
        self.isEncrypted = isEncrypted
    }

    /// 비밀번호가 있어야 풀 수 있는지 여부입니다. 빈 파일과 폴더는 암호가 걸려 있어도 그냥 풉니다.
    public var needsPassword: Bool {
        isEncrypted && !isDirectory && uncompressedSize > 0
    }
}

/// 압축 해제 계획 옵션입니다.
public struct ArchiveExtractOptions: Codable, Equatable, Sendable {
    public var wrapMode: ArchiveWrapMode
    public var originalDisposition: ArchiveOriginalDisposition
    /// 기존 이름과 충돌할 때의 정책입니다. `nil`이면 사용자에게 물어야 합니다.
    public var conflictPolicy: TransferConflictPolicy?
    /// 전개 후 총 크기 상한(바이트)입니다. 압축 폭탄 방어용입니다.
    public var maxExpandedBytes: Int64
    /// 사용 가능한 여유 공간(바이트)입니다. 모르면 `nil`입니다.
    public var availableBytes: Int64?

    public init(
        wrapMode: ArchiveWrapMode = .auto,
        originalDisposition: ArchiveOriginalDisposition = .keep,
        conflictPolicy: TransferConflictPolicy? = nil,
        maxExpandedBytes: Int64 = 20 * 1_024 * 1_024 * 1_024,
        availableBytes: Int64? = nil
    ) {
        self.wrapMode = wrapMode
        self.originalDisposition = originalDisposition
        self.conflictPolicy = conflictPolicy
        self.maxExpandedBytes = maxExpandedBytes
        self.availableBytes = availableBytes
    }
}

/// 계획된 항목의 처리 방식입니다.
public enum PlannedArchiveEntryAction: String, Codable, Sendable {
    case extract
    case skip
    case rename

    public var koreanTitle: String {
        switch self {
        case .extract: "풀기"
        case .skip: "건너뛰기"
        case .rename: "이름 바꿔 풀기"
        }
    }
}

/// 계획된 압축 항목 하나입니다. 경로는 모두 NFC입니다.
public struct PlannedArchiveEntry: Codable, Equatable, Sendable {
    public var originalPath: String
    public var outputPath: String
    public var action: PlannedArchiveEntryAction
    public var isDirectory: Bool
    public var uncompressedSize: Int64
    public var isEncrypted: Bool
    /// 기존 항목을 덮어써야 하는지 여부입니다. 정책이 명시된 경우에만 `true`입니다.
    public var replacesExisting: Bool

    public init(
        originalPath: String,
        outputPath: String,
        action: PlannedArchiveEntryAction,
        isDirectory: Bool,
        uncompressedSize: Int64,
        isEncrypted: Bool = false,
        replacesExisting: Bool = false
    ) {
        self.originalPath = originalPath
        self.outputPath = outputPath
        self.action = action
        self.isDirectory = isDirectory
        self.uncompressedSize = uncompressedSize
        self.isEncrypted = isEncrypted
        self.replacesExisting = replacesExisting
    }
}

/// 압축 해제 계획 결과입니다.
public struct ArchiveExtractPlan: Codable, Equatable, Sendable {
    public var archiveName: String
    /// 감싸는 폴더 이름입니다. 감싸지 않으면 `nil`입니다.
    public var targetFolderName: String?
    public var entries: [PlannedArchiveEntry]
    /// 실제로 풀 항목(건너뛰기 제외)의 전개 후 총 크기입니다.
    public var totalExpandedBytes: Int64
    public var warnings: [String]
    public var conflictPolicy: TransferConflictPolicy?
    public var originalDisposition: ArchiveOriginalDisposition

    public init(
        archiveName: String,
        targetFolderName: String?,
        entries: [PlannedArchiveEntry],
        totalExpandedBytes: Int64,
        warnings: [String] = [],
        conflictPolicy: TransferConflictPolicy? = nil,
        originalDisposition: ArchiveOriginalDisposition = .keep
    ) {
        self.archiveName = archiveName
        self.targetFolderName = targetFolderName
        self.entries = entries
        self.totalExpandedBytes = totalExpandedBytes
        self.warnings = warnings
        self.conflictPolicy = conflictPolicy
        self.originalDisposition = originalDisposition
    }

    /// 암호가 걸린 항목이 있는지 여부입니다.
    public var hasEncryptedEntries: Bool {
        entries.contains(where: \.isEncrypted)
    }

    /// 새로 만들 폴더의 상대 경로입니다. 상위 폴더가 항상 먼저 옵니다.
    public var folderPaths: [String] {
        var paths: [String] = []
        var seen: Set<String> = []
        for entry in entries where entry.action != .skip {
            var components = entry.outputPath.split(separator: "/")
            if !entry.isDirectory {
                components.removeLast()
            }
            for count in components.indices.map({ $0 + 1 }) {
                let path = components.prefix(count).joined(separator: "/")
                if seen.insert(path).inserted {
                    paths.append(path)
                }
            }
        }
        return paths
    }
}

/// 압축 해제 계획 오류입니다. 비밀번호 같은 민감정보를 담지 않습니다.
public enum ArchiveExtractError: Error, Equatable, Sendable, LocalizedError {
    case emptyArchive
    case invalidArchiveName
    /// Zip Slip 등 대상 폴더 밖으로 나가는 경로입니다.
    case unsafeEntryPath(path: String)
    case symlinkBlocked(path: String)
    case invalidEntryName(path: String)
    /// NFC·대소문자 기준으로 겹치는 항목 쌍입니다.
    case entryNameCollision(first: String, second: String)
    /// 기존 이름과 충돌하는데 정책이 정해지지 않았습니다. 사용자에게 물어야 합니다.
    case existingNameConflict(name: String)
    case expandedSizeLimitExceeded(limitBytes: Int64)
    case insufficientSpace(neededBytes: Int64, availableBytes: Int64)
    case invalidWrapName
    /// 올릴 폴더나 사본이 준비되지 않은 파일이 있습니다.
    case uploadNotPrepared

    public var koreanMessage: String {
        switch self {
        case .emptyArchive: "압축 파일 안에 항목이 없어요."
        case .invalidArchiveName: "압축 파일 이름으로는 폴더를 만들 수 없어요. 폴더 이름을 직접 정해 주세요."
        case let .unsafeEntryPath(path):
            "안전하지 않은 경로가 들어 있어서 풀 수 없어요: \(path)"
        case let .symlinkBlocked(path):
            "링크가 들어 있는 압축 파일은 안전을 위해 풀 수 없어요: \(path)"
        case let .invalidEntryName(path):
            "보관함에서 쓸 수 없는 이름이 들어 있어요: \(path)"
        case let .entryNameCollision(first, second):
            "이름이 겹치는 항목이 있어서 풀 수 없어요. 파일명 인코딩을 바꿔 보세요: \(first) / \(second)"
        case let .existingNameConflict(name):
            "같은 이름이 이미 있어요. 처리 방법을 골라 주세요: \(name)"
        case let .expandedSizeLimitExceeded(limitBytes):
            "풀면 \(Self.sizeText(limitBytes))보다 커져서 이 기기에서는 풀 수 없어요."
        case let .insufficientSpace(neededBytes, _):
            "기기 저장 공간이 부족해서 압축을 풀 수 없어요. 풀려면 \(Self.sizeText(neededBytes))가 필요해요."
        case .invalidWrapName: "만들 폴더 이름을 확인해 주세요. 비워 두거나 / \\ : * ? \" < > | 문자를 쓸 수 없어요."
        case .uploadNotPrepared: "올릴 준비를 마치지 못했어요. 다시 시도해 주세요."
        }
    }

    public var errorDescription: String? {
        koreanMessage
    }

    private static func sizeText(_ byteCount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .binary)
    }
}

/// 압축 해제 계획 순수 로직입니다.
///
/// Zip Slip, 심볼릭 링크, 이름 충돌 쌍, 압축 폭탄, 여유 공간을
/// 실제 해제 전에 모두 검사합니다.
public enum ArchiveExtractPlanner {
    /// 해제 계획을 세웁니다.
    ///
    /// - Parameter existingNames: 대상 폴더에 이미 있는 최상위 이름 목록입니다.
    public static func plan(
        archiveName: String,
        entries: [ArchiveEntrySummary],
        options: ArchiveExtractOptions = ArchiveExtractOptions(),
        existingNames: [String] = []
    ) throws -> ArchiveExtractPlan {
        let normalizedArchiveName = VaultNameNormalizer()
            .normalizedName(archiveName.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !normalizedArchiveName.isEmpty, !normalizedArchiveName.contains("/") else {
            throw ArchiveExtractError.invalidArchiveName
        }
        guard !entries.isEmpty else {
            throw ArchiveExtractError.emptyArchive
        }

        var warnings: [String] = []
        let validated = try validateEntries(entries, warnings: &warnings)
        let wrap = try resolveWrap(
            archiveName: normalizedArchiveName,
            entries: validated,
            mode: options.wrapMode
        )
        var planned = validated.map { entry in
            PlannedArchiveEntry(
                originalPath: entry.path,
                outputPath: wrap.map { "\($0)/\(entry.path)" } ?? entry.path,
                action: .extract,
                isDirectory: entry.isDirectory,
                uncompressedSize: entry.uncompressedSize,
                isEncrypted: entry.isEncrypted
            )
        }
        let finalFolderName = try applyExistingNameConflicts(
            planned: &planned,
            targetFolderName: wrap,
            existingNames: existingNames,
            policy: options.conflictPolicy,
            warnings: &warnings
        )

        let active = planned.filter { $0.action != .skip }
        let totalExpanded = try checkLimits(active: active, options: options)

        let encryptedCount = active.count(where: \.isEncrypted)
        if encryptedCount > 0 {
            warnings.append("암호가 걸린 항목이 \(encryptedCount)개 있습니다.")
        }
        return ArchiveExtractPlan(
            archiveName: normalizedArchiveName,
            targetFolderName: finalFolderName,
            entries: planned,
            totalExpandedBytes: totalExpanded,
            warnings: warnings,
            conflictPolicy: options.conflictPolicy,
            originalDisposition: options.originalDisposition
        )
    }

    /// 원본 압축 파일 처리 실행 여부를 결정합니다.
    ///
    /// 업로드 확인 비율이 정확히 100%일 때만 휴지통 이동을 허용합니다.
    public static func originalDispositionDecision(
        disposition: ArchiveOriginalDisposition,
        uploadConfirmedFraction: Double
    ) -> ArchiveOriginalDispositionDecision {
        guard disposition == .trashAfterUpload, uploadConfirmedFraction == 1.0 else {
            return .kept
        }
        return .moveToTrash
    }

    /// 풀어 둔 사본을 업로드 전송 배치로 바꿉니다.
    ///
    /// 폴더나 사본이 하나라도 빠졌으면 엉뚱한 곳에 올리지 않도록 오류를 던집니다.
    /// - Parameters:
    ///   - folderPath: 압축을 푸는 보관함 폴더입니다(표시용).
    ///   - stagedFiles: `outputPath`별 사본입니다.
    ///   - folderIDs: 상대 폴더 경로별 Drive ID입니다. 빈 문자열은 `folderPath`입니다.
    public static func makeUploadBatch(
        plan: ArchiveExtractPlan,
        folderPath: String,
        stagedFiles: [String: StagedUploadFile],
        folderIDs: [String: String]
    ) throws -> TransferBatch {
        var batch = TransferBatch(
            direction: .upload,
            title: plan.targetFolderName ?? archiveStem(plan.archiveName),
            conflictPolicy: plan.conflictPolicy
        )
        batch.destinationDisplay = VaultUploadPlanner.destinationDisplay(of: folderPath)
        batch.destinationPath = folderPath
        batch.items = try plan.entries
            .filter { $0.action != .skip && !$0.isDirectory }
            .map { entry in
                let path = entry.outputPath as NSString
                guard let file = stagedFiles[entry.outputPath],
                      let parentID = folderIDs[path.deletingLastPathComponent]
                else {
                    throw ArchiveExtractError.uploadNotPrepared
                }
                return TransferItem(
                    batchID: batch.id,
                    direction: .upload,
                    name: path.lastPathComponent,
                    relativePath: entry.outputPath,
                    sourceReference: file.reference,
                    destinationParentID: parentID,
                    totalBytes: file.byteCount,
                    resolvedConflictPolicy: plan.conflictPolicy
                )
            }
        return batch
    }

    /// 확장자를 뗀 압축파일명입니다. `.tar.gz` 같은 이중 확장자도 처리합니다.
    static func archiveStem(_ archiveName: String) -> String {
        let doubleExtensions = [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"]
        let lowered = archiveName.lowercased()
        for suffix in doubleExtensions where lowered.hasSuffix(suffix) {
            return String(archiveName.dropLast(suffix.count))
        }
        let stem = (archiveName as NSString).deletingPathExtension
        return stem.isEmpty ? archiveName : stem
    }
}

extension ArchiveExtractPlanner {
    // MARK: - 한도 검사

    /// 전개 크기와 여유 공간 한도를 검사하고 전개 총량을 돌려줍니다.
    ///
    /// 로그나 빈 이미지는 정상 파일도 수백 배로 줄어들어 압축 비율은 보지 않습니다.
    private static func checkLimits(
        active: [PlannedArchiveEntry],
        options: ArchiveExtractOptions
    ) throws -> Int64 {
        let totalExpanded = clampedTotal(active.filter { !$0.isDirectory }.map(\.uncompressedSize))
        if totalExpanded > options.maxExpandedBytes {
            throw ArchiveExtractError.expandedSizeLimitExceeded(limitBytes: options.maxExpandedBytes)
        }
        if let available = options.availableBytes, totalExpanded > available {
            throw ArchiveExtractError.insufficientSpace(
                neededBytes: totalExpanded,
                availableBytes: available
            )
        }
        return totalExpanded
    }

    // MARK: - 경로 검증

    private static func validateEntries(
        _ entries: [ArchiveEntrySummary],
        warnings: inout [String]
    ) throws -> [ArchiveEntrySummary] {
        var validated: [ArchiveEntrySummary] = []
        var pathByKey: [String: String] = [:]
        var prefixByKey: [String: String] = [:]
        var fileKeys: Set<String> = []
        var convertedBackslash = false

        for entry in entries {
            if entry.isSymlink {
                throw ArchiveExtractError.symlinkBlocked(path: entry.path)
            }
            guard entry.uncompressedSize >= 0, entry.compressedSize >= 0 else {
                throw ArchiveExtractError.invalidEntryName(path: entry.path)
            }
            let components = try safeComponents(of: entry.path, convertedBackslash: &convertedBackslash)
            var validatedComponents: [String] = []
            for component in components {
                do {
                    try validatedComponents.append(VaultNameValidator.validatedName(component))
                } catch {
                    throw ArchiveExtractError.invalidEntryName(path: entry.path)
                }
            }
            let path = validatedComponents.joined(separator: "/")
            let key = VaultNameValidator.nameKey(path)

            try checkPrefixCollisions(
                components: validatedComponents,
                path: path,
                pathByKey: pathByKey,
                prefixByKey: &prefixByKey,
                fileKeys: fileKeys
            )

            if let existingPath = pathByKey[key] {
                let existingIsDirectory = validated.first(where: { $0.path == existingPath })?.isDirectory ?? false
                if existingIsDirectory, entry.isDirectory, existingPath == path {
                    continue // 중복된 폴더 항목은 하나로 합칩니다.
                }
                throw ArchiveExtractError.entryNameCollision(first: existingPath, second: path)
            }
            // 이미 본 항목이 이 경로 아래에 있으면 이 항목이 파일일 때 충돌입니다.
            if !entry.isDirectory, let folderPath = prefixByKey[key] {
                throw ArchiveExtractError.entryNameCollision(first: path, second: folderPath)
            }
            pathByKey[key] = path
            if !entry.isDirectory {
                fileKeys.insert(key)
            }
            var normalized = entry
            normalized.path = path
            validated.append(normalized)
        }
        if convertedBackslash {
            warnings.append("백슬래시 경로 구분자를 변환했습니다.")
        }
        return validated
    }

    /// 상위 경로가 파일이거나 대소문자만 다른 폴더 쌍이면 충돌로 봅니다.
    private static func checkPrefixCollisions(
        components: [String],
        path: String,
        pathByKey: [String: String],
        prefixByKey: inout [String: String],
        fileKeys: Set<String>
    ) throws {
        var prefix = ""
        for (index, component) in components.enumerated() where index < components.count - 1 {
            prefix = index == 0 ? component : "\(prefix)/\(component)"
            let prefixKey = VaultNameValidator.nameKey(prefix)
            if fileKeys.contains(prefixKey) {
                throw ArchiveExtractError.entryNameCollision(
                    first: pathByKey[prefixKey] ?? prefix,
                    second: path
                )
            }
            if let existingPrefix = prefixByKey[prefixKey], existingPrefix != prefix {
                throw ArchiveExtractError.entryNameCollision(first: existingPrefix, second: prefix)
            }
            prefixByKey[prefixKey] = prefix
        }
    }

    /// Zip Slip 검사를 통과한 경로 구성 요소를 돌려줍니다.
    private static func safeComponents(
        of rawPath: String,
        convertedBackslash: inout Bool
    ) throws -> [String] {
        let path = VaultNameNormalizer().normalizedName(rawPath)
        guard !path.isEmpty else {
            throw ArchiveExtractError.invalidEntryName(path: rawPath)
        }
        if path.hasPrefix("/") || path.hasPrefix("\\") {
            throw ArchiveExtractError.unsafeEntryPath(path: rawPath)
        }
        // 드라이브 문자(C:, C:\, C:/)는 탈출 경로로 봅니다.
        let scalars = Array(path.unicodeScalars)
        if scalars.count >= 2, scalars[1] == ":",
           (65 ... 90).contains(scalars[0].value) || (97 ... 122).contains(scalars[0].value)
        {
            throw ArchiveExtractError.unsafeEntryPath(path: rawPath)
        }
        if path.contains("\\") {
            convertedBackslash = true
        }
        let unified = path.replacingOccurrences(of: "\\", with: "/")
        var components: [String] = []
        for component in unified.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(component)
            if part == ".." {
                throw ArchiveExtractError.unsafeEntryPath(path: rawPath)
            }
            if part == "." {
                continue
            }
            components.append(part)
        }
        guard !components.isEmpty else {
            throw ArchiveExtractError.invalidEntryName(path: rawPath)
        }
        return components
    }

    // MARK: - 감싸기

    private static func resolveWrap(
        archiveName: String,
        entries: [ArchiveEntrySummary],
        mode: ArchiveWrapMode
    ) throws -> String? {
        switch mode {
        case .none:
            return nil
        case let .custom(name):
            do {
                return try VaultNameValidator.validatedName(name, maxLength: 255)
            } catch {
                throw ArchiveExtractError.invalidWrapName
            }
        case .auto:
            if hasSingleRootFolder(entries) {
                return nil
            }
            let stem = archiveStem(archiveName)
            do {
                return try VaultNameValidator.validatedName(stem, maxLength: 255)
            } catch {
                throw ArchiveExtractError.invalidArchiveName
            }
        }
    }

    private static func hasSingleRootFolder(_ entries: [ArchiveEntrySummary]) -> Bool {
        let roots = Set(entries.map { $0.path.split(separator: "/").first.map(String.init) ?? $0.path })
        guard roots.count == 1, let root = roots.first else {
            return false
        }
        // 루트가 파일 하나뿐이면 폴더가 아닙니다.
        return entries.allSatisfy { entry in
            entry.path.hasPrefix(root + "/") || (entry.path == root && entry.isDirectory)
        }
    }

    // MARK: - 기존 이름 충돌

    private static func applyExistingNameConflicts(
        planned: inout [PlannedArchiveEntry],
        targetFolderName: String?,
        existingNames: [String],
        policy: TransferConflictPolicy?,
        warnings: inout [String]
    ) throws -> String? {
        let existingKeys = Set(existingNames.map(VaultNameValidator.nameKey))
        guard !existingKeys.isEmpty else {
            return targetFolderName
        }
        let topNames = Array(Set(planned.map { topComponent(of: $0.outputPath) })).sorted()
        let conflicting = topNames.filter { existingKeys.contains(VaultNameValidator.nameKey($0)) }
        guard !conflicting.isEmpty else {
            return targetFolderName
        }
        guard let policy else {
            throw ArchiveExtractError.existingNameConflict(name: conflicting[0])
        }

        var reservedNames = existingNames + topNames
        var finalFolderName = targetFolderName
        for topName in conflicting {
            switch policy {
            case .skip:
                for index in planned.indices where topComponent(of: planned[index].outputPath) == topName {
                    planned[index].action = .skip
                }
                warnings.append("같은 이름이 있어 건너뜁니다: \(topName)")
            case .replace:
                for index in planned.indices where topComponent(of: planned[index].outputPath) == topName {
                    planned[index].replacesExisting = true
                }
                warnings.append("같은 이름의 기존 항목을 덮어씁니다: \(topName)")
            case .keepBoth:
                let unique = MoveConflictPlanner.uniqueName(for: topName, existingNames: reservedNames)
                reservedNames.append(unique)
                for index in planned.indices where topComponent(of: planned[index].outputPath) == topName {
                    let rest = planned[index].outputPath.dropFirst(topName.count)
                    planned[index].outputPath = unique + rest
                    planned[index].action = .rename
                }
                if finalFolderName == topName {
                    finalFolderName = unique
                }
                warnings.append("같은 이름이 있어 이름을 바꿉니다: \(topName) → \(unique)")
            }
        }
        return finalFolderName
    }

    private static func topComponent(of path: String) -> String {
        path.split(separator: "/").first.map(String.init) ?? path
    }

    private static func clampedTotal(_ values: [Int64]) -> Int64 {
        var total: Int64 = 0
        for value in values {
            let result = total.addingReportingOverflow(value)
            guard !result.overflow else {
                return .max
            }
            total = result.partialValue
        }
        return total
    }
}

/// 압축 비밀번호 금고 오류입니다. 비밀번호 값을 담지 않습니다.
public enum ArchivePasswordVaultError: Error, Equatable, Sendable, LocalizedError {
    case emptyLabel
    case labelTooLong(maxLength: Int)
    case duplicateLabel
    case emptyPassword
    case passwordTooLong(maxLength: Int)
    case vaultFull(maxCount: Int)
    case corruptedData
    case storageFailed

    public var koreanMessage: String {
        switch self {
        case .emptyLabel: "비밀번호 이름을 입력해 주세요."
        case let .labelTooLong(maxLength):
            "비밀번호 이름은 \(maxLength)자까지 입력할 수 있어요."
        case .duplicateLabel: "같은 이름의 비밀번호가 이미 있어요. 다른 이름을 입력해 주세요."
        case .emptyPassword: "비밀번호를 입력해 주세요."
        case let .passwordTooLong(maxLength):
            "비밀번호는 \(maxLength)자까지 입력할 수 있어요."
        case let .vaultFull(maxCount):
            "비밀번호는 \(maxCount)개까지 저장할 수 있어요. 안 쓰는 비밀번호를 지워 주세요."
        case .corruptedData: "저장한 비밀번호를 읽을 수 없어요."
        case .storageFailed: "저장한 비밀번호를 읽거나 바꾸지 못했어요. 잠시 후 다시 시도해 주세요."
        }
    }

    public var errorDescription: String? {
        koreanMessage
    }
}

/// 저장된 압축 비밀번호 금고입니다.
///
/// 실제 저장은 `SecretStoring`(어댑터의 Keychain)이 맡고, 코어는
/// JSON 직렬화와 한도 검증만 합니다. 목록 조회는 라벨만 돌려줍니다.
/// 목록은 최근에 쓰거나 저장한 비밀번호가 앞에 옵니다.
public actor ArchivePasswordVault {
    public static let storageKey = "cloudvault.archivePasswords.v1"
    public static let maximumCount = 50
    public static let maximumLabelLength = 60
    public static let maximumPasswordLength = 500

    private struct StoredEntry: Codable {
        var label: String
        var password: String
    }

    private let store: any SecretStoring
    private let key: String

    public init(store: any SecretStoring, key: String = ArchivePasswordVault.storageKey) {
        self.store = store
        self.key = key
    }

    /// 비밀번호를 저장합니다. 다른 비밀번호를 덮어쓰지 않도록 같은 라벨은 거절합니다.
    public func add(label: String, password: String) async throws {
        let normalizedLabel = try Self.validatedLabel(label)
        guard !password.isEmpty else {
            throw ArchivePasswordVaultError.emptyPassword
        }
        guard password.count <= Self.maximumPasswordLength else {
            throw ArchivePasswordVaultError.passwordTooLong(maxLength: Self.maximumPasswordLength)
        }
        var entries = try await loadEntries()
        guard Self.index(of: normalizedLabel, in: entries) == nil else {
            throw ArchivePasswordVaultError.duplicateLabel
        }
        guard entries.count < Self.maximumCount else {
            throw ArchivePasswordVaultError.vaultFull(maxCount: Self.maximumCount)
        }
        entries.insert(StoredEntry(label: normalizedLabel, password: password), at: 0)
        try await saveEntries(entries)
    }

    /// 라벨을 바꿉니다. 비밀번호와 순서는 그대로입니다.
    public func rename(label: String, to newLabel: String) async throws {
        let normalizedLabel = try Self.validatedLabel(newLabel)
        var entries = try await loadEntries()
        guard let index = Self.index(of: label, in: entries) else { return }
        let existing = Self.index(of: normalizedLabel, in: entries)
        guard existing == nil || existing == index else {
            throw ArchivePasswordVaultError.duplicateLabel
        }
        entries[index].label = normalizedLabel
        try await saveEntries(entries)
    }

    /// 저장된 비밀번호입니다. 본인 확인을 거친 화면에서만 부르세요.
    public func password(label: String) async throws -> String? {
        let entries = try await loadEntries()
        return Self.index(of: label, in: entries).map { entries[$0].password }
    }

    /// 저장된 라벨 목록만 돌려줍니다. 비밀번호는 노출하지 않습니다.
    public func list() async throws -> [String] {
        try await loadEntries().map(\.label)
    }

    /// 저장된 비밀번호 개수입니다.
    public func count() async throws -> Int {
        try await loadEntries().count
    }

    /// 라벨로 삭제합니다. 있었으면 `true`를 돌려줍니다.
    @discardableResult
    public func remove(label: String) async throws -> Bool {
        var entries = try await loadEntries()
        guard let index = Self.index(of: label, in: entries) else {
            return false
        }
        entries.remove(at: index)
        try await saveEntries(entries)
        return true
    }

    /// 저장된 비밀번호를 최근에 쓴 순서로 시도하고, 성공한 라벨을 돌려줍니다.
    /// 성공한 비밀번호는 다음에 먼저 시도하도록 맨 앞으로 옮깁니다.
    ///
    /// 비밀번호는 시도 클로저에만 전달되며 오류나 결과에 담기지 않습니다.
    public func trySavedPasswords(
        using attempt: @Sendable (String) async throws -> Bool
    ) async throws -> String? {
        for entry in try await loadEntries() {
            try Task.checkCancellation()
            if try await attempt(entry.password) {
                try? await moveToFront(label: entry.label)
                return entry.label
            }
        }
        return nil
    }

    private func moveToFront(label: String) async throws {
        // 시도하는 동안 목록이 바뀌었을 수 있어 다시 읽습니다.
        var entries = try await loadEntries()
        guard let index = Self.index(of: label, in: entries), index > 0 else { return }
        entries.insert(entries.remove(at: index), at: 0)
        try await saveEntries(entries)
    }

    private static func validatedLabel(_ label: String) throws -> String {
        let label = VaultNameNormalizer()
            .normalizedName(label.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !label.isEmpty else {
            throw ArchivePasswordVaultError.emptyLabel
        }
        guard label.count <= maximumLabelLength else {
            throw ArchivePasswordVaultError.labelTooLong(maxLength: maximumLabelLength)
        }
        return label
    }

    private static func index(of label: String, in entries: [StoredEntry]) -> Int? {
        let key = VaultNameValidator.nameKey(label.trimmingCharacters(in: .whitespacesAndNewlines))
        return entries.firstIndex { VaultNameValidator.nameKey($0.label) == key }
    }

    private func loadEntries() async throws -> [StoredEntry] {
        let raw: String?
        do {
            raw = try await store.secret(forKey: key)
        } catch {
            throw ArchivePasswordVaultError.storageFailed
        }
        guard let raw, !raw.isEmpty else {
            return []
        }
        guard let data = raw.data(using: .utf8),
              let entries = try? JSONDecoder().decode([StoredEntry].self, from: data)
        else {
            throw ArchivePasswordVaultError.corruptedData
        }
        return entries
    }

    private func saveEntries(_ entries: [StoredEntry]) async throws {
        do {
            if entries.isEmpty {
                try await store.setSecret(nil, forKey: key)
                return
            }
            let data = try JSONEncoder().encode(entries)
            guard let raw = String(data: data, encoding: .utf8) else {
                throw ArchivePasswordVaultError.storageFailed
            }
            try await store.setSecret(raw, forKey: key)
        } catch let error as ArchivePasswordVaultError {
            throw error
        } catch {
            throw ArchivePasswordVaultError.storageFailed
        }
    }
}

// swiftlint:enable cyclomatic_complexity function_body_length opening_brace
