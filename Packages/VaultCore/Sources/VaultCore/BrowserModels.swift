import Foundation
import VaultCrypto

/// 파일 종류입니다. PRD 4.1의 8종 틴트와 대응합니다.
public enum VaultFileKind: String, CaseIterable, Codable, Equatable, Sendable {
    case folder
    case image
    case video
    case audio
    case document
    case text
    case archive
    case app
    case unknown

    public var koreanTitle: String {
        switch self {
        case .folder: "폴더"
        case .image: "사진"
        case .video: "동영상"
        case .audio: "소리"
        case .document: "문서"
        case .text: "글"
        case .archive: "압축"
        case .app: "프로그램"
        case .unknown: "일반"
        }
    }

    /// 시스템 플레이어가 못 열어 VLC 화면으로 여는 소리 확장자입니다.
    public static let fallbackAudioExtensions: Set<String> = [
        "ogg", "oga", "opus", "spx", "wma", "ape", "mka", "amr", "wv", "tta", "ac3", "dts", "mp2", "mpc", "ra", "au",
    ]

    /// 움직일 수 있는 그림 확장자입니다. 정말 움직이는지는 뷰어가 파일을 열어 장면 수로 판단하므로,
    /// 새 형식이 나오면 여기에 확장자만 더하면 됩니다. PNG는 흔해서 뺐고, 확대하면 그때 확인합니다.
    public static let animatedImageExtensions: Set<String> = ["gif", "webp", "apng", "heics", "avif"]

    /// 동영상 옆에 두면 함께 불러오는 자막 파일 확장자입니다.
    public static let subtitleExtensions: Set<String> = ["srt", "smi", "ass", "ssa", "vtt", "sub"]

    /// 확장자(또는 폴더 여부)로 종류를 분류합니다.
    public static func classify(name: String, isDirectory: Bool) -> VaultFileKind {
        if isDirectory {
            return .folder
        }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        // 시스템 디코더(ImageIO)가 읽는 형식입니다. 못 읽는 그림(clip, kra, xcf)은 넣지 않습니다.
        case "jpg", "jpeg", "png", "gif", "heic", "heif", "heics", "webp", "bmp", "tiff", "tif", "avif",
             "jfif", "jpe", "jfi", "pjpeg", "pjp", "apng", "ico", "cur", "icns", "jxl", "jp2", "j2k", "jpf", "jpx",
             "psd", "tga", "exr", "hdr", "dds", "pbm", "pgm", "ppm",
             "dng", "raw", "cr2", "cr3", "nef", "nrw", "arw", "srf", "sr2", "orf", "rw2", "raf", "pef", "srw",
             "erf":
            return .image
        // shortcut: "ts"는 전부터 글(TypeScript)로 분류해 와서 그대로 둡니다. 동영상 .ts 요청이 오면 옮기세요.
        case "mp4", "mov", "m4v", "mkv", "avi", "wmv", "flv", "webm",
             "divx", "xvid", "mpg", "mpeg", "mpe", "m2v", "vob", "m2ts", "mts", "3gp", "3g2",
             "ogv", "ogm", "rm", "rmvb", "asf", "f4v", "mxf":
            return .video
        // shortcut: mid/midi는 두 플레이어 모두 못 틀어 뺐습니다. 요청이 오면 AVMIDIPlayer로 여세요.
        case "mp3", "m4a", "m4b", "aac", "wav", "flac", "aiff", "aif", "caf":
            return .audio
        case _ where fallbackAudioExtensions.contains(ext):
            return .audio
        // svg, ai, rtf는 QuickLook이 그려 줍니다.
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "hwp", "hwpx", "odt", "ods", "odp",
             "pages", "numbers", "key", "rtf", "svg", "ai", "epub", "mobi", "azw3", "djvu", "xps",
             "one", "pub", "vsd", "vsdx":
            return .document
        case "txt", "md", "log", "csv", "tsv", "json", "xml", "yaml", "yml", "ini", "cfg", "conf", "toml", "nfo",
             "srt", "smi", "ass", "ssa", "vtt", "sub", "lrc", "cue",
             "html", "htm", "css", "scss", "js", "jsx", "ts", "tsx", "swift", "kt", "java", "py", "c", "cpp",
             "h", "hpp", "cs", "go", "rs", "php", "rb", "sh", "sql", "lua", "bat", "cmd", "ps1", "vbs", "reg":
            return .text
        case "zip", "7z", "rar", "tar", "gz", "bz2", "xz", "tgz", "tbz2", "txz", "zst", "lz", "lzma", "lzh",
             "cab", "alz", "egg", "iso", "img", "vhd", "vhdx":
            return .archive
        case "app", "ipa", "dmg", "pkg", "exe", "msi", "apk", "dll", "sys", "deb", "rpm", "jar", "com", "scr",
             "lnk", "msix", "appx":
            return .app
        default:
            return .unknown
        }
    }
}

/// 탐색기가 다루는 보관함 항목입니다. 이름은 항상 NFC로 정규화됩니다.
///
/// `id`는 Drive 원본 식별자일 수 있으므로 로그·진단 리포트에 그대로 남기지 마세요.
public struct VaultBrowserItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isDirectory: Bool
    public var size: Int64
    public var modifiedAt: Date?
    public var parentID: String?
    /// 보관함 루트 기준 평문 경로입니다. 루트 항목은 `/이름` 형태입니다.
    public var path: String
    /// 최근 다운로드 위치 표시입니다. 없으면 `nil`입니다.
    public var lastDownloadLocation: String?

    public init(
        id: String,
        name: String,
        isDirectory: Bool,
        size: Int64 = 0,
        modifiedAt: Date? = nil,
        parentID: String? = nil,
        path: String,
        lastDownloadLocation: String? = nil
    ) {
        self.id = id
        self.name = VaultNameNormalizer().normalizedName(name)
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.parentID = parentID
        self.path = VaultPath.normalized(path)
        self.lastDownloadLocation = lastDownloadLocation
    }

    public var kind: VaultFileKind {
        VaultFileKind.classify(name: name, isDirectory: isDirectory)
    }

    /// 음악 플레이어(잠금 화면·이어 듣기)로 여는 소리 파일입니다. 나머지 소리는 VLC 화면으로 엽니다.
    public var playsInMusicPlayer: Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return kind == .audio && !VaultFileKind.fallbackAudioExtensions.contains(ext)
    }

    /// 목록에 썸네일을 보여 줄 수 있는 파일입니다. 음악은 파일에 든 앨범 그림을 씁니다.
    public var hasThumbnail: Bool {
        !isDirectory && (kind == .image || kind == .video || playsInMusicPlayer)
    }

    /// 뷰어에서 열면 원본을 받아 움직이는 그림인지 확인할 파일입니다.
    public var mayAnimate: Bool {
        kind == .image
            && VaultFileKind.animatedImageExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// 이 파일이 `video` 옆에 둔 자막 파일인지 여부입니다. 이름이 같거나("영화.srt"),
    /// 뒤에 언어 표시가 붙은 것("영화.ko.srt")을 자막으로 봅니다.
    public func isSubtitle(for video: VaultBrowserItem) -> Bool {
        let subtitleName = (name as NSString).deletingPathExtension.lowercased()
        let videoName = (video.name as NSString).deletingPathExtension.lowercased()
        return !isDirectory
            && VaultFileKind.subtitleExtensions.contains((name as NSString).pathExtension.lowercased())
            && VaultPath.parent(of: path) == VaultPath.parent(of: video.path)
            && (subtitleName == videoName || subtitleName.hasPrefix(videoName + "."))
    }

    /// 이름 비교 키입니다. NFC + 대소문자 무시로 통일합니다.
    public var nameKey: String {
        VaultNameValidator.nameKey(name)
    }
}

/// 보관함 내부 경로 도우미입니다. 경로는 `/`로 시작하고 세그먼트는 NFC입니다.
public enum VaultPath {
    public static let root = "/"

    /// 빈 세그먼트와 `.`을 제거하고 NFC로 정규화한 절대 경로를 돌려줍니다.
    public static func normalized(_ path: String) -> String {
        let segments = path.split(separator: "/").map {
            VaultNameNormalizer().normalizedName(String($0))
        }.filter { !$0.isEmpty && $0 != "." }
        return segments.isEmpty ? root : "/" + segments.joined(separator: "/")
    }

    public static func segments(of path: String) -> [String] {
        normalized(path).split(separator: "/").map(String.init)
    }

    public static func parent(of path: String) -> String {
        let parts = segments(of: path)
        guard parts.count > 1 else {
            return root
        }
        return "/" + parts.dropLast().joined(separator: "/")
    }

    public static func appending(_ name: String, to path: String) -> String {
        let base = normalized(path)
        let segment = VaultNameNormalizer().normalizedName(name)
        return base == root ? "/" + segment : base + "/" + segment
    }

    public static func lastComponent(of path: String) -> String {
        segments(of: path).last ?? "보관함"
    }
}

/// 브레드크럼 한 칸입니다.
public struct BreadcrumbSegment: Equatable, Identifiable, Sendable {
    public var title: String
    public var path: String

    public var id: String {
        path
    }

    public init(title: String, path: String) {
        self.title = title
        self.path = path
    }

    /// 루트부터 현재 폴더까지의 브레드크럼을 만듭니다.
    public static func trail(for path: String) -> [BreadcrumbSegment] {
        var result = [BreadcrumbSegment(title: "보관함", path: VaultPath.root)]
        var current = ""
        for segment in VaultPath.segments(of: path) {
            current += "/" + segment
            result.append(BreadcrumbSegment(title: segment, path: current))
        }
        return result
    }
}

/// 이름 검증 오류입니다. 사용자에게 그대로 보여줄 수 있는 한국어 메시지입니다.
public enum VaultNameError: Error, Equatable, Sendable, LocalizedError {
    case empty
    case tooLong(maxLength: Int)
    case forbiddenCharacter(Character)
    case reservedName
    case trailingDotOrSpace
    case duplicate

    public var errorDescription: String? {
        switch self {
        case .empty:
            "이름을 입력해 주세요."
        case let .tooLong(maxLength):
            "이름은 \(maxLength)자까지 입력할 수 있어요."
        case let .forbiddenCharacter(character):
            "이름에 '\(character)' 문자는 쓸 수 없어요."
        case .reservedName:
            "그 이름은 시스템에서 예약된 이름이라 쓸 수 없어요."
        case .trailingDotOrSpace:
            "이름 끝에는 마침표나 공백을 쓸 수 없어요."
        case .duplicate:
            "같은 이름이 이미 있어요. 다른 이름을 입력해 주세요."
        }
    }
}

/// Windows/iOS 호환 이름 검증입니다. 비교는 항상 NFC + 대소문자 무시입니다.
public enum VaultNameValidator {
    /// Windows 금지 문자와 경로 구분자입니다.
    public static let forbiddenCharacters: Set<Character> = ["<", ">", ":", "\"", "/", "\\", "|", "?", "*"]

    private static let reservedNames: Set<String> = [
        "con", "prn", "aux", "nul",
        "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
        "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9",
    ]

    /// 이름 비교 키입니다.
    public static func nameKey(_ name: String) -> String {
        VaultNameNormalizer().normalizedName(name).lowercased()
    }

    /// 검증에 통과한 NFC 이름을 돌려줍니다. 앞뒤 공백은 제거합니다.
    public static func validatedName(
        _ rawName: String,
        maxLength: Int? = nil,
        existingNames: [String] = []
    ) throws -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = VaultNameNormalizer().normalizedName(trimmed)
        guard !name.isEmpty else {
            throw VaultNameError.empty
        }
        if let maxLength, name.count > maxLength {
            throw VaultNameError.tooLong(maxLength: maxLength)
        }
        if name.hasSuffix(".") || name.hasSuffix(" ") {
            throw VaultNameError.trailingDotOrSpace
        }
        for character in name {
            let isControl = character.unicodeScalars.contains(where: { $0.value < 0x20 })
            if forbiddenCharacters.contains(character) || isControl {
                throw VaultNameError.forbiddenCharacter(character)
            }
        }
        let stem = (name as NSString).deletingPathExtension.lowercased()
        if reservedNames.contains(stem) || name == "." || name == ".." {
            throw VaultNameError.reservedName
        }
        let key = nameKey(name)
        if existingNames.contains(where: { nameKey($0) == key }) {
            throw VaultNameError.duplicate
        }
        return name
    }
}

/// 다중 선택 상태입니다.
public struct BrowserSelection: Equatable, Sendable {
    public private(set) var selectedIDs: Set<String>
    public var isSelectionMode: Bool

    public init(selectedIDs: Set<String> = [], isSelectionMode: Bool = false) {
        self.selectedIDs = selectedIDs
        self.isSelectionMode = isSelectionMode
    }

    public var isEmpty: Bool {
        selectedIDs.isEmpty
    }

    public var count: Int {
        selectedIDs.count
    }

    public func isSelected(_ id: String) -> Bool {
        selectedIDs.contains(id)
    }

    public mutating func toggle(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    public mutating func select(_ id: String) {
        selectedIDs.insert(id)
    }

    public mutating func selectAll(_ ids: [String]) {
        selectedIDs.formUnion(ids)
    }

    /// 드래그 선택 실시간 갱신용으로 선택 집합을 통째로 교체합니다.
    public mutating func replaceSelection(with ids: Set<String>) {
        selectedIDs = ids
    }

    public mutating func clear() {
        selectedIDs.removeAll()
    }

    public mutating func endSelectionMode() {
        isSelectionMode = false
        selectedIDs.removeAll()
    }

    /// 사라진 항목의 선택을 정리합니다.
    public mutating func retainOnly(existingIDs: Set<String>) {
        selectedIDs.formIntersection(existingIDs)
    }
}
