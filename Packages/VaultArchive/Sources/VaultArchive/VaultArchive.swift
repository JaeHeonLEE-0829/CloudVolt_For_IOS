// swiftlint:disable cyclomatic_complexity function_body_length opening_brace file_length type_body_length
import Foundation
import VaultCore

/// M7 압축 포맷 탐지·목록·추출의 공개 타입.
///
/// 외부 의존성을 추가하지 않는다는 결정(오프라인 재현성, Extension 메모리,
/// 라이선스)에 따라 ZIP/TAR/GZIP/BZIP2와 DEFLATE는 순수 Swift로 자체 구현한다.
/// 7z/RAR/XZ는 탐지만 하고 `ArchiveError.unsupportedFormat`을 던지며,
/// 향후 어댑터는 `ArchiveEngineProviding` 경계 뒤에 연결한다.
public enum ArchiveFormat: String, CaseIterable, Equatable, Sendable {
    case zip
    case sevenZip = "7z"
    case rar
    case tar
    case gzip = "gz"
    case tarGzip = "tar.gz"
    case bzip2 = "bz2"
    case tarBzip2 = "tar.bz2"
    case xz
    case tarXz = "tar.xz"
    case unknown

    /// 현재 자체 엔진이 목록/추출까지 지원하는 포맷인지 여부.
    public var isSupportedByBuiltInEngine: Bool {
        switch self {
        case .zip, .tar, .gzip, .tarGzip, .bzip2, .tarBzip2:
            true
        case .sevenZip, .rar, .xz, .tarXz, .unknown:
            false
        }
    }

    /// 사용자에게 보여줄 한국어 포맷 이름.
    public var displayName: String {
        switch self {
        case .zip: "ZIP"
        case .sevenZip: "7z"
        case .rar: "RAR"
        case .tar: "TAR"
        case .gzip: "GZIP"
        case .tarGzip: "TAR.GZ"
        case .bzip2: "BZIP2"
        case .tarBzip2: "TAR.BZ2"
        case .xz: "XZ"
        case .tarXz: "TAR.XZ"
        case .unknown: "알 수 없는 형식"
        }
    }
}

/// 아카이브 항목 하나의 요약. VaultCore의 요약 타입과는 별개로,
/// 코디네이터가 나중에 연결할 수 있도록 VaultArchive 자체 타입을 쓴다.
public struct ArchiveEntry: Equatable, Sendable {
    /// 아카이브 내부 경로(디코딩된 파일명). 디렉터리는 끝의 `/`를 유지한다.
    public var path: String
    /// 압축 해제 후 크기(바이트). GZIP 단일 파일은 ISIZE 기준이라
    /// 4GiB 이상에서는 실제 크기와 다를 수 있다.
    public var size: UInt64
    /// 압축된 크기(바이트). 알 수 없으면 nil.
    public var compressedSize: UInt64?
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var isHardLink: Bool
    /// 심링크/하드링크 대상 경로. 링크가 아니면 nil.
    public var linkTarget: String?
    /// 암호화 여부(ZIP 전통 암호화/AES 포함).
    public var isEncrypted: Bool
    /// CRC-32. 포맷이 제공하지 않으면 nil.
    public var crc32: UInt32?

    public init(
        path: String,
        size: UInt64,
        compressedSize: UInt64? = nil,
        isDirectory: Bool = false,
        isSymlink: Bool = false,
        isHardLink: Bool = false,
        linkTarget: String? = nil,
        isEncrypted: Bool = false,
        crc32: UInt32? = nil
    ) {
        self.path = path
        self.size = size
        self.compressedSize = compressedSize
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.isHardLink = isHardLink
        self.linkTarget = linkTarget
        self.isEncrypted = isEncrypted
        self.crc32 = crc32
    }
}

/// 아카이브 처리 오류. 메시지는 한국어로 제공하며, 비밀번호 등
/// 비밀값은 어떤 경우에도 오류에 포함하지 않는다.
public enum ArchiveError: Error, Equatable, Sendable, LocalizedError {
    /// 탐지는 됐지만 자체 엔진이 지원하지 않는 포맷(7z/RAR/XZ 등).
    case unsupportedFormat(ArchiveFormat)
    /// 암호화된 항목인데 비밀번호를 받지 못했다.
    case passwordRequired(entryPath: String)
    /// 비밀번호가 항목과 맞지 않는다.
    case wrongPassword(entryPath: String)
    /// 지원하지 않는 압축 방식(ZIP method 등).
    case unsupportedCompressionMethod(method: UInt16, entryPath: String)
    /// 지원하지 않는 기능(분할 아카이브 단일 파트, 다중 디스크 등).
    case unsupportedFeature(String)
    /// 구조가 깨졌거나 검증에 실패한 아카이브.
    case corrupt(String)
    /// 데이터가 중간에 잘렸다.
    case truncated(String)
    /// CRC-32 불일치.
    case crcMismatch(entryPath: String)
    /// 대상 폴더 밖으로 나가는 경로(Zip Slip).
    case unsafePath(String)
    /// 심링크/하드링크 항목은 파일로 풀지 않는다.
    case linkBlocked(entryPath: String)
    /// 덮어쓰기 금지 정책에서 이미 존재하는 파일과 충돌.
    case alreadyExists(path: String)
    /// 압축 해제 결과가 상한을 초과(압축 폭탄 방어).
    case outputTooLarge(limitBytes: Int)
    /// 명시한 인코딩으로 파일명을 디코딩할 수 없다.
    case invalidNameEncoding
    /// 요청한 항목이 아카이브에 없다.
    case entryNotFound(path: String)
    /// 분할 세트에 빠진 파트가 있어 결합할 수 없다.
    case incompleteSplitSet(missingFileNames: [String])
    /// 같은 번호의 분할 파트가 여러 개라 어느 것을 쓸지 알 수 없다.
    case duplicateSplitParts(fileNames: [String])
    /// 분할 파트의 데이터가 호출자로부터 전달되지 않았다.
    case splitPartDataMissing(fileName: String)
    /// 파트 번호가 0인 파일이 섞여 있어 분할 파트로 볼 수 없다.
    case invalidSplitParts(fileNames: [String])
    /// 결합한 분할 세트 크기가 허용 상한을 초과했다.
    case splitSetTooLarge(limitBytes: Int)
    /// 항목 수가 허용 상한을 초과했다.
    case tooManyEntries(limit: Int)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFormat(format):
            "\(format.displayName) 형식은 아직 지원하지 않습니다."
        case let .passwordRequired(entryPath):
            "'\(entryPath)' 항목은 암호화되어 있어 비밀번호가 필요합니다."
        case let .wrongPassword(entryPath):
            "비밀번호가 '\(entryPath)' 항목과 맞지 않습니다."
        case let .unsupportedCompressionMethod(method, entryPath):
            "'\(entryPath)' 항목의 압축 방식(\(method))은 지원하지 않습니다."
        case let .unsupportedFeature(detail):
            "지원하지 않는 기능입니다: \(detail)"
        case let .corrupt(detail):
            "압축 파일이 손상되었습니다: \(detail)"
        case let .truncated(detail):
            "압축 파일이 중간에 잘렸습니다: \(detail)"
        case let .crcMismatch(entryPath):
            "'\(entryPath)' 항목의 CRC 검사가 실패했습니다. 파일이 손상되었을 수 있습니다."
        case let .unsafePath(path):
            "'\(path)' 경로는 대상 폴더 밖을 가리켜 추출을 중단했습니다."
        case let .linkBlocked(entryPath):
            "'\(entryPath)' 링크 항목은 안전을 위해 추출하지 않습니다."
        case let .alreadyExists(path):
            "'\(path)' 파일이 이미 있어 덮어쓰지 않았습니다."
        case let .outputTooLarge(limitBytes):
            "압축 해제 결과가 허용 상한(\(limitBytes)바이트)을 초과했습니다."
        case .invalidNameEncoding:
            "선택한 인코딩으로 파일명을 읽을 수 없습니다."
        case let .entryNotFound(path):
            "'\(path)' 항목을 압축 파일에서 찾을 수 없습니다."
        case let .incompleteSplitSet(missingFileNames):
            "분할 압축 세트에서 \(missingFileNames.joined(separator: ", ")) 파트가 없습니다. 빠진 파트를 같은 폴더에 넣은 뒤 다시 시도해 주세요."
        case let .duplicateSplitParts(fileNames):
            "같은 번호의 분할 파트가 여러 개 있습니다: \(fileNames.joined(separator: ", ")). 하나만 남기고 다시 시도해 주세요."
        case let .splitPartDataMissing(fileName):
            "'\(fileName)' 파트의 데이터를 읽지 못했습니다. 파트가 모두 같은 폴더에 있는지 확인해 주세요."
        case let .invalidSplitParts(fileNames):
            "\(fileNames.joined(separator: ", ")) 파일은 파트 번호가 0이라 분할 파트로 볼 수 없습니다. 파일명을 확인해 주세요."
        case let .splitSetTooLarge(limitBytes):
            "분할 파트를 결합한 크기가 허용 상한(\(limitBytes)바이트)을 초과했습니다."
        case let .tooManyEntries(limit):
            "압축 파일 안의 항목이 \(limit)개를 넘습니다."
        }
    }
}

/// 향후 7z/RAR/XZ 어댑터를 연결할 경계.
/// 자체 엔진(`ArchiveReader`)도 이 프로토콜을 따른다.
public protocol ArchiveEngineProviding: Sendable {
    var supportedFormats: Set<ArchiveFormat> { get }
    func listEntries(
        data: Data,
        fileName: String,
        nameEncoding: ArchiveNameEncodingChoice
    ) throws -> [ArchiveEntry]
    func extractEntry(
        data: Data,
        fileName: String,
        entryPath: String,
        nameEncoding: ArchiveNameEncodingChoice
    ) throws -> Data
}

/// 확장자와 매직 바이트로 포맷을 탐지한다.
/// 매직 바이트가 있으면 우선하되, GZIP 내부가 TAR인지는 파일명으로만
/// 알 수 있어 `.tar.gz` 계열 확장자를 함께 본다.
public enum ArchiveFormatDetector {
    public static func detect(fileName: String, data: Data) -> ArchiveFormat {
        let byExtension = detectByExtension(fileName: fileName)
        guard !data.isEmpty else { return byExtension }
        let byMagic = detectByMagic(data: data)
        switch byMagic {
        case .unknown:
            return byExtension
        case .gzip:
            return byExtension == .tarGzip ? .tarGzip : .gzip
        case .bzip2:
            return byExtension == .tarBzip2 ? .tarBzip2 : .bzip2
        case .xz:
            return byExtension == .tarXz ? .tarXz : .xz
        default:
            return byMagic
        }
    }

    public static func detectByExtension(fileName: String) -> ArchiveFormat {
        var name = (fileName as NSString).lastPathComponent.lowercased()
        // 분할 파트 접미사(.001 등)를 떼고 본체 확장자로 판정한다.
        // 파트가 1000개를 넘으면 네 자리 이상이 될 수 있다.
        if let groups = captures(
            in: name,
            pattern: #"^(.+?)\.(tar\.gz|tar\.bz2|tar\.xz|zip|7z|rar|tar|gz|bz2|xz)\.\d{3,}$"#
        ) {
            name = "\(groups[0]).\(groups[1])"
        } else if captures(in: name, pattern: #"^(.+)\.part\d+\.rar$"#) != nil {
            return .rar
        } else if captures(in: name, pattern: #"^(.+)\.r\d{2}$"#) != nil {
            return .rar
        } else if captures(in: name, pattern: #"^(.+)\.z\d{2}$"#) != nil {
            return .zip
        }

        if name.hasSuffix(".tar.gz") || name.hasSuffix(".tgz") { return .tarGzip }
        if name.hasSuffix(".tar.bz2") || name.hasSuffix(".tbz2") || name.hasSuffix(".tbz") { return .tarBzip2 }
        if name.hasSuffix(".tar.xz") || name.hasSuffix(".txz") { return .tarXz }
        if name.hasSuffix(".zip") { return .zip }
        if name.hasSuffix(".7z") { return .sevenZip }
        if name.hasSuffix(".rar") { return .rar }
        if name.hasSuffix(".tar") { return .tar }
        if name.hasSuffix(".gz") || name.hasSuffix(".gzip") { return .gzip }
        if name.hasSuffix(".bz2") || name.hasSuffix(".bz") { return .bzip2 }
        if name.hasSuffix(".xz") { return .xz }
        return .unknown
    }

    public static func detectByMagic(data: Data) -> ArchiveFormat {
        let bytes = [UInt8](data.prefix(520))
        func hasPrefix(_ magic: [UInt8]) -> Bool {
            bytes.count >= magic.count && Array(bytes[..<magic.count]) == magic
        }
        if hasPrefix([0x50, 0x4B, 0x03, 0x04]) || hasPrefix([0x50, 0x4B, 0x05, 0x06])
            || hasPrefix([0x50, 0x4B, 0x07, 0x08])
        {
            return .zip
        }
        if hasPrefix([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return .sevenZip }
        if hasPrefix([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])
            || hasPrefix([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])
        {
            return .rar
        }
        if hasPrefix([0x1F, 0x8B]) { return .gzip }
        if bytes.count >= 4, bytes[0] == 0x42, bytes[1] == 0x5A, bytes[2] == 0x68,
           (0x31 ... 0x39).contains(bytes[3])
        {
            return .bzip2
        }
        if hasPrefix([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00, 0x00]) { return .xz }
        if bytes.count >= 262, Array(bytes[257 ..< 262]) == Array("ustar".utf8) {
            return .tar
        }
        return .unknown
    }

    static func captures(in name: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name))
        else { return nil }
        let groups = (1 ..< match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: name).map { String(name[$0]) }
        }
        return groups.count == match.numberOfRanges - 1 ? groups : nil
    }
}

/// 분할 아카이브 세트 하나.
///
/// 파일명 패턴만으로 인식하며, 파트 내용은 보지 않는다. 따라서
/// 마지막 파트가 더 있는지는 `.z01` 계열(마지막 `.zip` 존재 여부로
/// 확정 가능)을 제외하면 파일명만으로 알 수 없고, `isComplete`는
/// "보유 범위 안에서 누락·중복이 없다"는 뜻이다. 이 한계는
/// `guidanceMessage`에 한국어로 함께 안내한다.
public struct ArchiveSplitSet: Equatable, Sendable {
    /// 분할 방식. 결합 가능 여부와 안내 문구가 방식마다 다르다.
    public enum Style: String, Equatable, Sendable {
        /// `name.zip.001`처럼 원본 바이트를 그대로 자른 번호 접미사 방식.
        case numberedSuffix
        /// `name.part1.rar` 방식.
        case partRar
        /// `name.rar` + `name.r00` 구형 RAR 방식.
        case oldRar
        /// `name.z01` + 마지막 `name.zip` 스팬(다중 디스크) ZIP 방식.
        case spannedZip

        /// 사용자에게 보여줄 한국어 방식 이름.
        public var displayName: String {
            switch self {
            case .numberedSuffix: "번호 접미사 분할"
            case .partRar: "part 번호 분할"
            case .oldRar: "구형 RAR 분할"
            case .spannedZip: "스팬 ZIP 분할"
            }
        }
    }

    public struct Part: Equatable, Sendable {
        public var fileName: String
        /// 1부터 시작하는 파트 번호. `.z01` 계열의 마지막 `.zip` 파트는
        /// 번호를 알 수 없어 -1로 표시한다.
        public var index: Int

        public init(fileName: String, index: Int) {
            self.fileName = fileName
            self.index = index
        }
    }

    /// 확장자를 뗀 본체 이름(예: `backup`).
    public var baseName: String
    public var format: ArchiveFormat
    public var style: Style
    /// 파트 번호 순으로 정렬된 보유 파트.
    public var parts: [Part]
    /// 빠진 파트 번호. `.z01` 계열에서 마지막 `.zip`이 없으면
    /// 번호 대신 `missingFileNames`에 나타난다.
    public var missingIndices: [Int]
    /// 빠진 것으로 추정되는 파일명.
    public var missingFileNames: [String]
    /// 같은 번호로 두 개 이상 있는 파트 번호.
    public var duplicateIndices: [Int]
    /// 중복된 번호에 해당하는 파일명 전체.
    public var duplicateFileNames: [String]
    /// 파트 번호가 0이라 분할 파트로 볼 수 없는 파일명.
    public var invalidFileNames: [String]

    /// 보유 범위 안에서 누락·중복·무효 파트가 없는지 여부.
    /// 뒤쪽 파트가 더 있는지는 파일명만으로 확정할 수 없다.
    public var isComplete: Bool {
        missingIndices.isEmpty && missingFileNames.isEmpty
            && duplicateIndices.isEmpty && invalidFileNames.isEmpty
    }

    /// 결합 후 원본으로 볼 파일명(예: `backup.zip`).
    /// 형식을 모르는 `.001` 세트는 본체 이름만 반환한다.
    public var archiveFileName: String {
        format == .unknown ? baseName : "\(baseName).\(format.rawValue)"
    }

    public init(
        baseName: String,
        format: ArchiveFormat,
        style: Style = .numberedSuffix,
        parts: [Part],
        missingIndices: [Int],
        missingFileNames: [String],
        duplicateIndices: [Int] = [],
        duplicateFileNames: [String] = [],
        invalidFileNames: [String] = []
    ) {
        self.baseName = baseName
        self.format = format
        self.style = style
        self.parts = parts
        self.missingIndices = missingIndices
        self.missingFileNames = missingFileNames
        self.duplicateIndices = duplicateIndices
        self.duplicateFileNames = duplicateFileNames
        self.invalidFileNames = invalidFileNames
    }

    /// 파일명 목록에서 분할 세트를 묶고 누락·중복·무효 파트를 찾는다.
    /// 인식 패턴: `name.zip.001`, `name.7z.001`, `name.tar.gz.001`,
    /// `name.part1.rar`(자리수 패딩 유지), `name.rar`+`name.r00`,
    /// `name.z01`+`name.zip`, `name.001`(형식 미상).
    /// 분할이 아닌 파일은 결과에 포함하지 않는다. 파일명은 비교 전에
    /// NFC로 정규화하므로 반환되는 파트 파일명도 NFC이다.
    public static func group(fileNames: [String]) -> [ArchiveSplitSet] {
        struct Bucket {
            var baseName: String
            var format: ArchiveFormat
            var style: Style
            var parts: [Part] = []
            var invalidFileNames: [String] = []
            /// 번호 자리수 패딩 폭(part01.rar의 2, zip.001의 3).
            var numberWidth: Int = 0
            var hasFinalZip = false
        }

        var buckets: [String: Bucket] = [:]
        var order: [String] = []

        func bucketKey(base: String, format: ArchiveFormat, style: Style) -> String {
            "\(style.rawValue)|\(format.rawValue)|\(base.lowercased())"
        }

        func add(
            base: String,
            format: ArchiveFormat,
            style: Style,
            part: Part,
            numberWidth: Int = 0
        ) {
            let key = bucketKey(base: base, format: format, style: style)
            if buckets[key] == nil {
                buckets[key] = Bucket(baseName: base, format: format, style: style)
                order.append(key)
            }
            if part.index < 1 {
                // 0번 파트는 존재하지 않는다. 세트에는 남기되 무효로 표시한다.
                buckets[key]?.invalidFileNames.append(part.fileName)
            } else {
                buckets[key]?.parts.append(part)
            }
            if numberWidth > 0, buckets[key]?.numberWidth == 0 {
                buckets[key]?.numberWidth = numberWidth
            }
        }

        // .rar/.zip 단독 파일은 같은 이름의 .rNN/.zNN이 있을 때만 세트에 합류한다.
        var plainRar: [String: String] = [:]
        var plainZip: [String: String] = [:]
        var seenNames: Set<String> = []

        for fileName in fileNames {
            let name = (fileName as NSString).lastPathComponent
                .precomposedStringWithCanonicalMapping
            // 같은 파일명이 목록에 두 번 들어온 것은 중복 파트가 아니다.
            guard seenNames.insert(name).inserted else { continue }
            if let groups = ArchiveFormatDetector.captures(
                   in: name,
                   pattern: #"^(.+?)\.(tar\.gz|tar\.bz2|tar\.xz|zip|7z|rar|tar|gz|bz2|xz)\.(\d{3,})$"#
               ),
               let index = Int(groups[2])
            {
                let format = ArchiveFormatDetector.detectByExtension(
                    fileName: "x.\(groups[1].lowercased())"
                )
                add(
                    base: groups[0],
                    format: format,
                    style: .numberedSuffix,
                    part: Part(fileName: name, index: index),
                    numberWidth: groups[2].count
                )
            } else if let groups = ArchiveFormatDetector.captures(
                          in: name, pattern: #"^(.+)\.part(\d+)\.rar$"#
                      ),
                      let index = Int(groups[1])
            {
                add(
                    base: groups[0],
                    format: .rar,
                    style: .partRar,
                    part: Part(fileName: name, index: index),
                    numberWidth: groups[1].count
                )
            } else if let groups = ArchiveFormatDetector.captures(
                          in: name, pattern: #"^(.+)\.r(\d{2})$"#
                      ),
                      let number = Int(groups[1])
            {
                // 구형 RAR: .rar가 1번, .r00이 2번, .r01이 3번...
                add(
                    base: groups[0],
                    format: .rar,
                    style: .oldRar,
                    part: Part(fileName: name, index: number + 2)
                )
            } else if let groups = ArchiveFormatDetector.captures(
                          in: name, pattern: #"^(.+)\.z(\d{2})$"#
                      ),
                      let number = Int(groups[1])
            {
                add(
                    base: groups[0],
                    format: .zip,
                    style: .spannedZip,
                    part: Part(fileName: name, index: number)
                )
            } else if let groups = ArchiveFormatDetector.captures(
                          in: name, pattern: #"^(.+)\.(\d{3})$"#
                      ),
                      let index = Int(groups[1])
            {
                add(
                    base: groups[0],
                    format: .unknown,
                    style: .numberedSuffix,
                    part: Part(fileName: name, index: index),
                    numberWidth: groups[1].count
                )
            } else if name.lowercased().hasSuffix(".rar") {
                plainRar[String(name.dropLast(4)).lowercased()] = name
            } else if name.lowercased().hasSuffix(".zip") {
                plainZip[String(name.dropLast(4)).lowercased()] = name
            }
        }

        for key in order {
            guard var bucket = buckets[key] else { continue }
            switch bucket.style {
            case .oldRar:
                if let first = plainRar[bucket.baseName.lowercased()] {
                    bucket.parts.append(Part(fileName: first, index: 1))
                }
            case .spannedZip:
                if let final = plainZip[bucket.baseName.lowercased()] {
                    bucket.parts.append(Part(fileName: final, index: -1))
                    bucket.hasFinalZip = true
                }
            case .numberedSuffix, .partRar:
                break
            }
            buckets[key] = bucket
        }

        return order.compactMap { key in
            guard let bucket = buckets[key],
                  !bucket.parts.isEmpty || !bucket.invalidFileNames.isEmpty
            else { return nil }
            let sorted = bucket.parts.sorted { lhs, rhs in
                let leftIndex = lhs.index < 0 ? Int.max : lhs.index
                let rightIndex = rhs.index < 0 ? Int.max : rhs.index
                if leftIndex != rightIndex { return leftIndex < rightIndex }
                return lhs.fileName < rhs.fileName
            }
            let present = Set(sorted.map(\.index).filter { $0 > 0 })
            let maxIndex = present.max() ?? 0
            var missingIndices: [Int] = []
            var missingNames: [String] = []

            func padded(_ index: Int, minimumWidth: Int) -> String {
                let width = max(minimumWidth, bucket.numberWidth)
                let digits = String(index)
                return digits.count >= width
                    ? digits
                    : String(repeating: "0", count: width - digits.count) + digits
            }

            func expectedName(index: Int) -> String {
                switch bucket.style {
                case .numberedSuffix:
                    let ext = bucket.format == .unknown ? "" : ".\(bucket.format.rawValue)"
                    return "\(bucket.baseName)\(ext).\(padded(index, minimumWidth: 3))"
                case .partRar:
                    return "\(bucket.baseName).part\(padded(index, minimumWidth: 1)).rar"
                case .oldRar:
                    return index == 1
                        ? "\(bucket.baseName).rar"
                        : "\(bucket.baseName).r\(String(format: "%02d", index - 2))"
                case .spannedZip:
                    return "\(bucket.baseName).z\(String(format: "%02d", index))"
                }
            }

            if maxIndex >= 1 {
                for index in 1 ... maxIndex where !present.contains(index) {
                    missingIndices.append(index)
                    missingNames.append(expectedName(index: index))
                }
            }
            if bucket.style == .spannedZip, !bucket.hasFinalZip {
                missingNames.append("\(bucket.baseName).zip")
            }

            var duplicateIndices: [Int] = []
            var duplicateFileNames: [String] = []
            for index in present.sorted() {
                let names = sorted.filter { $0.index == index }.map(\.fileName)
                if names.count > 1 {
                    duplicateIndices.append(index)
                    duplicateFileNames.append(contentsOf: names)
                }
            }

            return ArchiveSplitSet(
                baseName: bucket.baseName,
                format: bucket.format,
                style: bucket.style,
                parts: sorted,
                missingIndices: missingIndices,
                missingFileNames: missingNames,
                duplicateIndices: duplicateIndices,
                duplicateFileNames: duplicateFileNames,
                invalidFileNames: bucket.invalidFileNames
            )
        }
    }
}

/// 추출 경로 안전 검사(Zip Slip 방어).
public struct ArchivePathSafetyValidator: Sendable {
    public init() {}

    public func isSafeRelativePath(_ path: String) -> Bool {
        normalizedSafeRelativePath(path) != nil
    }

    /// `.` 컴포넌트와 끝의 `/`를 정리한 안전한 상대 경로.
    /// 절대 경로, `..`, 역슬래시, NUL, 빈 컴포넌트(`//`)가 있으면 nil.
    public func normalizedSafeRelativePath(_ path: String) -> String? {
        let normalized = path.precomposedStringWithCanonicalMapping
        guard !normalized.isEmpty,
              !normalized.hasPrefix("/"),
              !normalized.contains("\\"),
              !normalized.contains("\0"),
              !normalized.contains("//")
        else { return nil }
        var components: [String] = []
        for component in normalized.split(separator: "/", omittingEmptySubsequences: false) {
            if component == "." || component.isEmpty {
                continue
            }
            guard component != ".." else { return nil }
            components.append(String(component))
        }
        guard !components.isEmpty else { return nil }
        return components.joined(separator: "/")
    }
}

/// CRC-32(IEEE 802.3, ZIP/GZIP 공용).
public enum ArchiveCRC32 {
    private static let table: [UInt32] = (0 ..< 256).map { value in
        var crc = UInt32(value)
        for _ in 0 ..< 8 {
            crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
        }
        return crc
    }

    public static func checksum(_ data: Data) -> UInt32 {
        checksum([UInt8](data))
    }

    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        update(0xFFFF_FFFF, with: bytes) ^ 0xFFFF_FFFF
    }

    /// 나눠 읽은 조각을 이어서 계산한다. `0xFFFF_FFFF`에서 시작하고 끝나면 같은 값으로 XOR한다.
    static func update(_ crc: UInt32, with bytes: [UInt8]) -> UInt32 {
        var crc = crc
        for byte in bytes {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc
    }

    static func update(_ crc: UInt32, with byte: UInt8) -> UInt32 {
        table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
    }
}

public enum VaultArchiveModule {
    public static let appGroupIdentifier = VaultCoreModule.appGroupIdentifier
    public static let maximumSavedPasswordCount = 50
}

// swiftlint:enable cyclomatic_complexity function_body_length opening_brace file_length type_body_length
