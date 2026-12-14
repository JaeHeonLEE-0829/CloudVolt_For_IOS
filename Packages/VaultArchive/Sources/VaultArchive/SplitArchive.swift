// swiftlint:disable opening_brace cyclomatic_complexity function_body_length
import Foundation

/// 분할 세트 완성도 판정 결과. 여러 문제가 동시에 있을 수 있어
/// 집합으로 표현한다.
public struct ArchiveSplitSetIssues: OptionSet, Equatable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// 중간 파트(또는 스팬 ZIP의 마지막 `.zip`)가 없다.
    public static let missingParts = ArchiveSplitSetIssues(rawValue: 1 << 0)
    /// 같은 번호의 파트가 여러 개 있다.
    public static let duplicateParts = ArchiveSplitSetIssues(rawValue: 1 << 1)
    /// 파트 번호가 0인 파일이 섞여 있다.
    public static let invalidParts = ArchiveSplitSetIssues(rawValue: 1 << 2)
}

public extension ArchiveSplitSet {
    /// 완성도 문제 목록. 비어 있으면 보유 범위에서는 완전한 세트이다.
    var issues: ArchiveSplitSetIssues {
        var result: ArchiveSplitSetIssues = []
        if !missingIndices.isEmpty || !missingFileNames.isEmpty {
            result.insert(.missingParts)
        }
        if !duplicateIndices.isEmpty {
            result.insert(.duplicateParts)
        }
        if !invalidFileNames.isEmpty {
            result.insert(.invalidParts)
        }
        return result
    }

    /// 결합 후 자체 엔진으로 해제까지 이어질 수 있는 세트인지 여부.
    /// 형식을 모르는 `.001` 세트는 결합 후 매직 바이트로 판정하므로
    /// 일단 가능하다고 보며, 7z/RAR/XZ는 인식·완성도 안내까지만 한다.
    var isExtractableByBuiltInEngine: Bool {
        guard isComplete else { return false }
        switch style {
        case .numberedSuffix, .spannedZip:
            return format.isSupportedByBuiltInEngine || format == .unknown
        case .partRar, .oldRar:
            return false
        }
    }

    /// 세트 상태와 다음 행동을 알려 주는 한국어 안내 문구.
    var guidanceMessage: String {
        var sentences: [String] = []
        let formatName = format == .unknown ? "형식 미상" : format.displayName
        sentences.append(
            "'\(archiveFileName)' \(formatName) \(style.displayName) 세트입니다."
        )

        if !invalidFileNames.isEmpty {
            sentences.append(
                "\(invalidFileNames.joined(separator: ", ")) 파일은 파트 번호가 0이라 분할 파트로 볼 수 없습니다. 파일명을 확인해 주세요."
            )
        }
        if !duplicateFileNames.isEmpty {
            sentences.append(
                "같은 번호의 파트가 여러 개 있습니다: \(duplicateFileNames.joined(separator: ", ")). 하나만 남기고 다시 시도해 주세요."
            )
        }
        if !missingFileNames.isEmpty {
            sentences.append(
                "\(missingFileNames.joined(separator: ", ")) 파트가 없습니다. 빠진 파트를 같은 폴더에 넣은 뒤 다시 시도해 주세요."
            )
        }

        if isComplete {
            switch style {
            case .spannedZip:
                sentences.append(
                    "마지막 파트(\(archiveFileName))까지 있어 세트가 완성됐습니다. 결합 후 해제할 수 있습니다."
                )
            case .numberedSuffix, .partRar, .oldRar:
                let count = parts.count
                sentences.append(
                    "보유한 \(count)개 파트 범위에서는 누락이 없습니다."
                )
                sentences.append(
                    "다만 마지막 파트가 더 있는지는 파일명만으로 알 수 없으니, 해제에 실패하면 뒤쪽 파트가 있는지 확인해 주세요."
                )
            }
        }

        if format == .unknown {
            sentences.append("형식은 결합한 뒤 파일 내용을 보고 판정합니다.")
        } else if !format.isSupportedByBuiltInEngine {
            sentences.append(
                "\(format.displayName) 형식은 아직 해제를 지원하지 않지만, 세트 완성 여부는 확인할 수 있습니다."
            )
        }
        return sentences.joined(separator: " ")
    }
}

/// 분할 파트를 하나의 아카이브 데이터로 결합한다.
///
/// 번호 접미사 방식(`.zip.001` 등)은 원본 바이트를 그대로 자른 것이라
/// 순서대로 이어 붙이면 원본이 된다. 스팬 ZIP(`.z01` + `.zip`)은
/// 디스크 상대 오프셋을 결합 기준 절대 오프셋으로 패치해 기존 ZIP
/// 파서가 그대로 읽을 수 있게 정규화한다. 7z/RAR/XZ 세트는 결합해도
/// 해제 엔진이 없어 결합 자체를 거부하지는 않되, `ArchiveReader`의
/// 세트 API에서는 `ArchiveError.unsupportedFormat`으로 안내한다.
public enum ArchiveSplitCombiner {
    /// 결합 결과 기본 상한(512MiB). 파트 데이터가 이미 메모리에
    /// 올라온 상태이므로, 비정상적으로 큰 세트를 조기에 막는 용도이다.
    public static let defaultMaxCombinedBytes = 512 * 1_024 * 1_024

    /// 세트 완성도를 검증한다. 문제가 있으면 한국어 오류를 던진다.
    static func validate(_ set: ArchiveSplitSet) throws {
        if !set.invalidFileNames.isEmpty {
            throw ArchiveError.invalidSplitParts(fileNames: set.invalidFileNames)
        }
        if !set.duplicateFileNames.isEmpty {
            throw ArchiveError.duplicateSplitParts(fileNames: set.duplicateFileNames)
        }
        // 호출자가 직접 만든 세트라도 파트 번호 연속성을 다시 확인한다.
        let indices = Set(set.parts.map(\.index).filter { $0 > 0 })
        var missing = set.missingFileNames
        if let maxIndex = indices.max(), maxIndex >= 1 {
            for index in 1 ... maxIndex where !indices.contains(index) {
                let name: String = switch set.style {
                case .numberedSuffix:
                    "\(set.archiveFileName).\(String(format: "%03d", index))"
                case .partRar:
                    "\(set.baseName).part\(index).rar"
                case .oldRar:
                    index == 1
                        ? "\(set.baseName).rar"
                        : "\(set.baseName).r\(String(format: "%02d", index - 2))"
                case .spannedZip:
                    "\(set.baseName).z\(String(format: "%02d", index))"
                }
                if !missing.contains(name) {
                    missing.append(name)
                }
            }
        }
        if set.style == .spannedZip,
           !set.parts.contains(where: { $0.index < 0 }),
           !missing.contains(set.archiveFileName)
        {
            missing.append(set.archiveFileName)
        }
        if set.parts.isEmpty || !missing.isEmpty {
            throw ArchiveError.incompleteSplitSet(missingFileNames: missing)
        }
    }

    /// 파트를 번호 순으로 결합한다.
    /// - Parameter partData: 파트 파일명 → 데이터. 키는 NFC로
    ///   정규화해 비교하므로 NFD 파일명을 그대로 넘겨도 된다.
    public static func combine(
        set: ArchiveSplitSet,
        partData: [String: Data],
        maxCombinedBytes: Int = defaultMaxCombinedBytes
    ) throws -> Data {
        try validate(set)

        var normalizedData: [String: Data] = [:]
        for (fileName, data) in partData {
            let key = (fileName as NSString).lastPathComponent
                .precomposedStringWithCanonicalMapping
            if normalizedData[key] == nil {
                normalizedData[key] = data
            }
        }

        let ordered = set.parts.sorted { lhs, rhs in
            let leftIndex = lhs.index < 0 ? Int.max : lhs.index
            let rightIndex = rhs.index < 0 ? Int.max : rhs.index
            return leftIndex < rightIndex
        }

        var totalBytes = 0
        var chunks: [Data] = []
        for part in ordered {
            guard let data = partData[part.fileName]
                ?? normalizedData[part.fileName]
            else {
                throw ArchiveError.splitPartDataMissing(fileName: part.fileName)
            }
            totalBytes += data.count
            guard totalBytes <= maxCombinedBytes else {
                throw ArchiveError.splitSetTooLarge(limitBytes: maxCombinedBytes)
            }
            chunks.append(data)
        }

        var combined = Data()
        combined.reserveCapacity(totalBytes)
        for chunk in chunks {
            combined.append(chunk)
        }

        if set.style == .spannedZip {
            return try SpannedZipNormalizer.normalize(
                combined, partSizes: chunks.map(\.count)
            )
        }
        return combined
    }
}

public extension ArchiveReader {
    /// 분할 세트를 결합해 항목 목록을 읽는다.
    /// ZIP/TAR/GZIP/BZIP2 계열과 형식 미상(`.001`, 매직 바이트 판정)은
    /// 기존 엔진으로 이어지고, 7z/RAR/XZ는 인식 안내와 함께
    /// `ArchiveError.unsupportedFormat`을 던진다.
    func listEntries(
        splitSet set: ArchiveSplitSet,
        partData: [String: Data],
        nameEncoding: ArchiveNameEncodingChoice = .auto,
        maxCombinedBytes: Int = ArchiveSplitCombiner.defaultMaxCombinedBytes
    ) throws -> [ArchiveEntry] {
        let data = try combinedData(
            set: set, partData: partData, maxCombinedBytes: maxCombinedBytes
        )
        return try listEntries(
            data: data, fileName: set.archiveFileName, nameEncoding: nameEncoding
        )
    }

    /// 분할 세트를 결합해 항목 하나를 메모리로 추출한다.
    /// 출력 상한(`maxOutputBytes`)은 기존 추출과 동일하게 적용된다.
    func extractEntry(
        splitSet set: ArchiveSplitSet,
        partData: [String: Data],
        entryPath: String,
        nameEncoding: ArchiveNameEncodingChoice = .auto,
        maxCombinedBytes: Int = ArchiveSplitCombiner.defaultMaxCombinedBytes
    ) throws -> Data {
        let data = try combinedData(
            set: set, partData: partData, maxCombinedBytes: maxCombinedBytes
        )
        return try extractEntry(
            data: data,
            fileName: set.archiveFileName,
            entryPath: entryPath,
            nameEncoding: nameEncoding
        )
    }

    /// 분할 세트를 결합해 전체를 대상 폴더에 추출한다.
    /// Zip Slip·링크 차단·덮어쓰기 금지 등 기존 `extractAll`의
    /// 검증을 그대로 거친다.
    @discardableResult
    func extractAll(
        splitSet set: ArchiveSplitSet,
        partData: [String: Data],
        to destinationDirectory: URL,
        nameEncoding: ArchiveNameEncodingChoice = .auto,
        overwrite: Bool = false,
        maxCombinedBytes: Int = ArchiveSplitCombiner.defaultMaxCombinedBytes
    ) throws -> [URL] {
        let data = try combinedData(
            set: set, partData: partData, maxCombinedBytes: maxCombinedBytes
        )
        return try extractAll(
            data: data,
            fileName: set.archiveFileName,
            to: destinationDirectory,
            nameEncoding: nameEncoding,
            overwrite: overwrite
        )
    }

    private func combinedData(
        set: ArchiveSplitSet,
        partData: [String: Data],
        maxCombinedBytes: Int
    ) throws -> Data {
        // 완성도 문제를 먼저 알리고, 그다음 미지원 형식을 안내한다.
        try ArchiveSplitCombiner.validate(set)
        if set.format != .unknown, !set.format.isSupportedByBuiltInEngine {
            throw ArchiveError.unsupportedFormat(set.format)
        }
        return try ArchiveSplitCombiner.combine(
            set: set, partData: partData, maxCombinedBytes: maxCombinedBytes
        )
    }
}

/// 스팬(다중 디스크) ZIP 결합본 정규화.
///
/// 스팬 ZIP의 오프셋은 각 디스크 시작 기준 상대값이라, 단순 결합만
/// 하면 기존 파서가 다중 디스크로 거부한다. 파트 크기를 알므로
/// 디스크 시작 위치를 계산해 EOCD·중앙 디렉터리·ZIP64 레코드의
/// 디스크 번호와 오프셋을 결합본 기준 절대값으로 패치한다.
/// 구조가 예상과 다르면 손상 오류로 중단하며, 원본 파트는 건드리지
/// 않는다(결합본 복사본만 패치한다).
enum SpannedZipNormalizer {
    static func normalize(_ combined: Data, partSizes: [Int]) throws -> Data {
        var bytes = [UInt8](combined)
        var diskStarts: [Int] = []
        var running = 0
        for size in partSizes {
            diskStarts.append(running)
            running += size
        }
        let lastDisk = partSizes.count - 1
        guard lastDisk >= 1, bytes.count >= 22 else {
            throw ArchiveError.corrupt(
                "스팬 ZIP 파트가 부족합니다. 모든 파트를 같은 폴더에 넣었는지 확인해 주세요."
            )
        }

        func readU16(_ offset: Int) throws -> UInt16 {
            guard offset >= 0, offset + 2 <= bytes.count else {
                throw ArchiveError.truncated("스팬 ZIP 헤더가 중간에 잘렸습니다.")
            }
            return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func readU32(_ offset: Int) throws -> UInt32 {
            guard offset >= 0, offset + 4 <= bytes.count else {
                throw ArchiveError.truncated("스팬 ZIP 헤더가 중간에 잘렸습니다.")
            }
            return UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }
        func readU64(_ offset: Int) throws -> UInt64 {
            let low = try readU32(offset)
            let high = try readU32(offset + 4)
            return UInt64(low) | (UInt64(high) << 32)
        }
        func writeU16(_ value: UInt16, at offset: Int) {
            bytes[offset] = UInt8(value & 0xFF)
            bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        }
        func writeU32(_ value: UInt32, at offset: Int) {
            for shift in 0 ..< 4 {
                bytes[offset + shift] = UInt8((value >> (8 * shift)) & 0xFF)
            }
        }
        func writeU64(_ value: UInt64, at offset: Int) {
            for shift in 0 ..< 8 {
                bytes[offset + shift] = UInt8((value >> (8 * shift)) & 0xFF)
            }
        }
        func hasSignature(_ signature: UInt32, at offset: Int) -> Bool {
            offset >= 0 && offset + 4 <= bytes.count
                && (try? readU32(offset)) == signature
        }
        // 디스크 상대 오프셋을 절대 오프셋으로 바꾼다. 상대 해석이
        // 서명 검증에 실패하고 원본 값이 이미 절대값이면 그대로 둔다.
        func absoluteOffset(
            relative: UInt64,
            disk: Int,
            signature: UInt32
        ) throws -> Int {
            guard disk >= 0, disk <= lastDisk else {
                throw ArchiveError.corrupt(
                    "스팬 ZIP의 디스크 번호가 파트 수와 맞지 않습니다."
                )
            }
            let shifted = UInt64(diskStarts[disk]) + relative
            // 서명 0은 빈 아카이브처럼 확인할 서명이 없는 경우이다.
            if shifted <= UInt64(bytes.count),
               signature == 0 || hasSignature(signature, at: Int(shifted))
            {
                return Int(shifted)
            }
            if relative <= UInt64(bytes.count),
               hasSignature(signature, at: Int(relative))
            {
                return Int(relative)
            }
            throw ArchiveError.corrupt(
                "스팬 ZIP의 디렉터리 위치를 찾을 수 없습니다. 파트가 모두 맞는지 확인해 주세요."
            )
        }

        // EOCD 탐색(주석 포함).
        let searchStart = max(0, bytes.count - (22 + 65_535))
        var eocd: Int?
        var cursor = bytes.count - 22
        while cursor >= searchStart {
            if hasSignature(0x0605_4B50, at: cursor),
               try cursor + 22 + Int(readU16(cursor + 20)) == bytes.count
            {
                eocd = cursor
                break
            }
            cursor -= 1
        }
        guard let eocdOffset = eocd else {
            throw ArchiveError.corrupt(
                "스팬 ZIP의 중앙 디렉터리를 찾을 수 없습니다. 마지막 파트(.zip)가 맞는지 확인해 주세요."
            )
        }

        let eocdDisk = try Int(readU16(eocdOffset + 4))
        let directoryDisk = try Int(readU16(eocdOffset + 6))
        let entriesThisDisk = try readU16(eocdOffset + 8)
        let totalEntries = try readU16(eocdOffset + 10)
        var directoryOffset = try UInt64(readU32(eocdOffset + 16))
        let isZip64Directory = directoryOffset == 0xFFFF_FFFF
            || totalEntries == 0xFFFF
        guard eocdDisk == lastDisk || (eocdDisk == 0 && directoryDisk == 0) else {
            throw ArchiveError.corrupt(
                "스팬 ZIP의 마지막 디스크 번호가 파트 수와 맞지 않습니다. 빠진 파트가 있는지 확인해 주세요."
            )
        }
        _ = entriesThisDisk

        // ZIP64 로케이터/레코드가 있으면 먼저 패치하고, 중앙
        // 디렉터리 위치는 레코드 값을 우선한다.
        var zip64TotalEntries: UInt64?
        if eocdOffset >= 20, hasSignature(0x0706_4B50, at: eocdOffset - 20) {
            let locator = eocdOffset - 20
            let recordDisk = try Int(readU32(locator + 4))
            let recordRelative = try readU64(locator + 8)
            let recordOffset = try absoluteOffset(
                relative: recordRelative, disk: recordDisk, signature: 0x0606_4B50
            )
            let recordDirectoryDisk = try Int(readU32(recordOffset + 20))
            let recordTotal = try readU64(recordOffset + 32)
            let recordDirectoryOffset = try readU64(recordOffset + 48)
            let absoluteDirectory = try absoluteOffset(
                relative: recordDirectoryOffset,
                disk: recordDirectoryDisk,
                signature: recordTotal == 0 ? 0 : 0x0201_4B50
            )
            directoryOffset = UInt64(absoluteDirectory)
            zip64TotalEntries = recordTotal
            writeU32(0, at: recordOffset + 16)
            writeU32(0, at: recordOffset + 20)
            writeU64(recordTotal, at: recordOffset + 24)
            writeU64(UInt64(absoluteDirectory), at: recordOffset + 48)
            writeU32(0, at: locator + 4)
            writeU64(UInt64(recordOffset), at: locator + 8)
            writeU32(1, at: locator + 16)
        } else if isZip64Directory {
            throw ArchiveError.corrupt("ZIP64 로케이터를 찾을 수 없습니다.")
        } else {
            directoryOffset = try UInt64(absoluteOffset(
                relative: directoryOffset,
                disk: directoryDisk,
                signature: totalEntries == 0 ? 0 : 0x0201_4B50
            ))
        }

        let entryCount = zip64TotalEntries ?? UInt64(totalEntries)
        guard entryCount <= UInt64(Int.max),
              directoryOffset <= UInt64(bytes.count)
        else {
            throw ArchiveError.corrupt("스팬 ZIP 중앙 디렉터리 위치가 범위를 벗어났습니다.")
        }

        // 중앙 디렉터리 항목별 디스크 번호·로컬 헤더 오프셋 패치.
        var offset = Int(directoryOffset)
        for _ in 0 ..< Int(entryCount) {
            guard hasSignature(0x0201_4B50, at: offset) else {
                throw ArchiveError.corrupt("스팬 ZIP 중앙 디렉터리 서명이 올바르지 않습니다.")
            }
            let nameLength = try Int(readU16(offset + 28))
            let extraLength = try Int(readU16(offset + 30))
            let commentLength = try Int(readU16(offset + 32))
            let size = try readU32(offset + 24)
            let compressedSize = try readU32(offset + 20)
            var diskStart = try UInt64(readU16(offset + 34))
            var localOffset = try UInt64(readU32(offset + 42))
            var diskStartField: Int?
            var localOffsetField: Int?
            var localOffsetIs64 = false
            var diskStartIs64 = false

            // ZIP64 extra: 포화(saturated)된 필드만 순서대로 들어 있다.
            var extraCursor = offset + 46 + nameLength
            let extraEnd = extraCursor + extraLength
            guard extraEnd <= bytes.count else {
                throw ArchiveError.truncated("스팬 ZIP 확장 필드가 잘렸습니다.")
            }
            while extraCursor + 4 <= extraEnd {
                let tag = try readU16(extraCursor)
                let length = try Int(readU16(extraCursor + 2))
                let body = extraCursor + 4
                guard body + length <= extraEnd else {
                    throw ArchiveError.corrupt("스팬 ZIP 확장 필드가 잘렸습니다.")
                }
                if tag == 0x0001 {
                    var field = body
                    if size == 0xFFFF_FFFF {
                        field += 8
                    }
                    if compressedSize == 0xFFFF_FFFF {
                        field += 8
                    }
                    if localOffset == 0xFFFF_FFFF {
                        guard field + 8 <= body + length else {
                            throw ArchiveError.corrupt("ZIP64 확장 필드가 잘렸습니다.")
                        }
                        localOffset = try readU64(field)
                        localOffsetField = field
                        localOffsetIs64 = true
                        field += 8
                    }
                    if diskStart == 0xFFFF {
                        guard field + 4 <= body + length else {
                            throw ArchiveError.corrupt("ZIP64 확장 필드가 잘렸습니다.")
                        }
                        diskStart = try UInt64(readU32(field))
                        diskStartField = field
                        diskStartIs64 = true
                    }
                }
                extraCursor = body + length
            }

            let absoluteLocal = try absoluteOffset(
                relative: localOffset,
                disk: Int(diskStart),
                signature: 0x0403_4B50
            )
            if let localOffsetField, localOffsetIs64 {
                writeU64(UInt64(absoluteLocal), at: localOffsetField)
            } else if absoluteLocal <= Int(UInt32.max) {
                writeU32(UInt32(absoluteLocal), at: offset + 42)
            } else {
                throw ArchiveError.corrupt("스팬 ZIP 로컬 헤더 오프셋이 범위를 벗어났습니다.")
            }
            if let diskStartField, diskStartIs64 {
                writeU32(0, at: diskStartField)
            }
            writeU16(0, at: offset + 34)

            offset += 46 + nameLength + extraLength + commentLength
            guard offset <= bytes.count else {
                throw ArchiveError.truncated("스팬 ZIP 중앙 디렉터리가 잘렸습니다.")
            }
        }

        // EOCD를 단일 디스크 형태로 패치한다.
        writeU16(0, at: eocdOffset + 4)
        writeU16(0, at: eocdOffset + 6)
        writeU16(totalEntries, at: eocdOffset + 8)
        if !isZip64Directory, directoryOffset <= UInt64(UInt32.max) {
            writeU32(UInt32(directoryOffset), at: eocdOffset + 16)
        }
        return Data(bytes)
    }
}

// swiftlint:enable opening_brace cyclomatic_complexity function_body_length
