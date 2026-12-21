import Foundation

/// 영상 초경량 사본(480p / 720p)의 이름 규약입니다.
///
/// 데스크톱 `CloudVault` v13.19(`src/shared/liteCopy.ts`)와 같은 규칙을 씁니다.
/// 사본은 원본과 같은 폴더에 원본의 전체 이름 뒤에 고정 꼬리를 붙여 둡니다.
///
///     <원본 이름>.__cv<480p|720p>.s<원본 크기 base36>.mp4
///
/// 화질과 원본 크기가 암호화된 이름 안에만 들어가므로 별도 매니페스트 없이
/// 두 기기가 이름만으로 같은 사본을 찾습니다. 이름이 이 규칙에 맞으면 보관함의
/// 항목이 아니라 원본에 딸린 사본으로 다룹니다(목록·검색·색인에서 숨김).
public enum LiteCopyName {
    /// 경량 사본의 화질입니다. 값은 그대로 이름에 들어갑니다.
    public enum Quality: String, CaseIterable, Codable, Equatable, Sendable {
        case p480 = "480p"
        case p720 = "720p"
    }

    /// 사본 이름에서 읽은 정보입니다.
    public struct Companion: Equatable, Sendable {
        public var sourceName: String
        public var quality: Quality
        /// 사본을 만들 때의 원본 크기(바이트)입니다.
        public var sourceSize: Int64

        public init(sourceName: String, quality: Quality, sourceSize: Int64) {
            self.sourceName = sourceName
            self.quality = quality
            self.sourceSize = sourceSize
        }
    }

    /// 낡음·고아 판정에 쓰는 폴더 항목 한 줄입니다.
    public struct FolderEntry: Equatable, Sendable {
        public var name: String
        public var isDirectory: Bool
        public var size: Int64
        public var modifiedAt: Date?

        public init(name: String, isDirectory: Bool = false, size: Int64 = 0, modifiedAt: Date? = nil) {
            self.name = name
            self.isDirectory = isDirectory
            self.size = size
            self.modifiedAt = modifiedAt
        }

        public init(_ item: VaultBrowserItem) {
            self.init(
                name: item.name,
                isDirectory: item.isDirectory,
                size: item.size,
                modifiedAt: item.modifiedAt
            )
        }
    }

    /// 원본이 이름을 바꾸거나 옮겨질 때 따라 옮길 사본 이름의 쌍입니다.
    public struct RenamePair: Equatable, Sendable {
        public var fromName: String
        public var toName: String

        public init(fromName: String, toName: String) {
            self.fromName = fromName
            self.toName = toName
        }
    }

    /// 사본이 원본과 지금 어떤 관계인지입니다.
    public enum Standing: String, Equatable, Sendable {
        /// 아직 원본과 같은 파일을 가리킵니다.
        case current
        /// 원본은 있지만 크기가 다르거나 원본이 더 나중에 바뀌어 낡았습니다.
        case stale
        /// 원본이 같은 폴더에 없습니다.
        case orphan
    }

    /// 원본 경로에서 기대하는 사본 경로 한 건입니다.
    public struct CompanionPath: Equatable, Sendable {
        public var quality: Quality
        public var path: String

        public init(quality: Quality, path: String) {
            self.quality = quality
            self.path = path
        }
    }

    /// 사본을 만들 수 있는 화질 목록입니다(낮은 화질부터).
    public static let qualities: [Quality] = [.p480, .p720]
    /// rclone crypt 표준 이름 암호화가 안전하게 감당하는 평문 이름 조각의 최대 UTF-8 바이트 수입니다.
    public static let maxNameBytes = 143
    /// 사본 이름 꼬리의 예약 표시입니다.
    public static let tag = ".__cv"
    /// 사본은 항상 MP4(H.264 + AAC)라 두 플레이어가 확장자로 알아봅니다.
    public static let fileExtension = ".mp4"
    /// 사본보다 원본 수정 시각이 이만큼 더 늦으면 다른 파일로 봅니다(시계 오차 여유 포함).
    public static let staleSlackSeconds: TimeInterval = 2 * 60
    /// JavaScript `Number.isSafeInteger`와 같은 상한입니다(데스크톱과 같은 이름만 쓰도록).
    public static let maxSafeSize: Int64 = 9_007_199_254_740_991

    /// 경량 사본을 만들 수 없는 이유를 사용자 문구로 담습니다.
    public enum Refusal {
        public static let notVideo = "동영상 파일만 경량 사본을 만들 수 있습니다."
        public static let copyItself = "이미 경량 사본인 파일이라 경량 사본을 만들 수 없습니다."
        public static let empty = "빈 파일은 변환할 수 없습니다."
        public static let tooLong = "파일 이름이 너무 길어 사본 이름을 만들 수 없습니다. 이름을 조금 줄인 뒤 다시 시도하세요."
    }

    // MARK: - 이름 규칙

    /// `name`이 경량 사본 이름인지 여부입니다(예약 표시가 있고 `.mp4`로 끝나며 규칙에 맞아야 함).
    public static func isCompanionName(_ name: String) -> Bool {
        parse(name) != nil
    }

    /// 사본 이름 꼬리의 예약 표시 모양인지 여부입니다(규칙에 어긋난 이름도 참).
    public static func isCompanionPattern(_ name: String) -> Bool {
        name.contains(tag) && name.hasSuffix(fileExtension)
    }

    /// 사본 이름을 읽습니다. 규칙에 맞지 않으면 `nil`입니다.
    ///
    /// 크기 base36은 `toString(36)`이 쓰는 꼴만 받습니다(앞의 0 없음, 소문자만).
    /// 그래야 한 원본·한 화질에 이름이 언제나 하나로 정해집니다.
    public static func parse(_ name: String) -> Companion? {
        guard name.hasSuffix(fileExtension) else {
            return nil
        }
        let body = String(name.dropLast(fileExtension.count))
        guard let tagRange = body.range(of: tag, options: .backwards),
              tagRange.lowerBound > body.startIndex
        else {
            return nil
        }
        let sourceName = String(body[..<tagRange.lowerBound])
        let rest = String(body[tagRange.upperBound...])
        let quality: Quality
        let sizeText: String
        if rest.hasPrefix("480p.s") {
            quality = .p480
            sizeText = String(rest.dropFirst("480p.s".count))
        } else if rest.hasPrefix("720p.s") {
            quality = .p720
            sizeText = String(rest.dropFirst("720p.s".count))
        } else {
            return nil
        }
        guard let sourceSize = parseSize36(sizeText), !sourceName.isEmpty, !isCompanionPattern(sourceName) else {
            return nil
        }
        return Companion(sourceName: sourceName, quality: quality, sourceSize: sourceSize)
    }

    /// `sourceName` 원본을 `quality`로 만들 때의 사본 이름입니다.
    public static func companionName(sourceName: String, quality: Quality, sourceSize: Int64) -> String {
        "\(sourceName)\(tag)\(quality.rawValue).s\(base36(sourceSize))\(fileExtension)"
    }

    /// 이름이 rclone crypt의 이름 한도(143 UTF-8 바이트) 안에 드는지 여부입니다.
    public static func companionNameFits(_ name: String) -> Bool {
        name.utf8.count <= maxNameBytes
    }

    /// 원본 이름이 경량 사본을 만들 수 있는지 여부입니다.
    public static func canMakeLiteCopy(
        name: String,
        isDirectory: Bool,
        size: Int64,
        quality: Quality? = nil
    ) -> Bool {
        guard !isDirectory, size > 0, VaultFileKind.classify(name: name, isDirectory: false) == .video, !name.contains(tag) else {
            return false
        }
        let candidates = quality.map { [$0] } ?? qualities
        return candidates.contains { companionNameFits(companionName(sourceName: name, quality: $0, sourceSize: size)) }
    }

    /// 이 파일·이 화질로 경량 사본을 만들 수 없는 이유입니다. 만들 수 있으면 `nil`입니다.
    public static func makeCopyRefusal(
        name: String,
        isDirectory: Bool,
        size: Int64,
        quality: Quality
    ) -> String? {
        if isDirectory || VaultFileKind.classify(name: name, isDirectory: isDirectory) != .video {
            return Refusal.notVideo
        }
        if name.contains(tag) {
            return Refusal.copyItself
        }
        if size <= 0 {
            return Refusal.empty
        }
        if !companionNameFits(companionName(sourceName: name, quality: quality, sourceSize: size)) {
            return Refusal.tooLong
        }
        return nil
    }

    /// `sourcePath` 동영상의 화질별 사본 경로입니다(이름만 계산).
    public static func companionPaths(sourcePath: String, sourceSize: Int64) -> [CompanionPath] {
        let slash = sourcePath.lastIndex(of: "/")
        let directory = slash.map { String(sourcePath[..<$0]) } ?? ""
        let name = slash.map { String(sourcePath[sourcePath.index(after: $0)...]) } ?? sourcePath
        return qualities.map { quality in
            let copyName = companionName(sourceName: name, quality: quality, sourceSize: sourceSize)
            return CompanionPath(quality: quality, path: directory.isEmpty ? copyName : "\(directory)/\(copyName)")
        }
    }

    // MARK: - 내부

    private static let base36Digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")

    private static func base36(_ value: Int64) -> String {
        guard value > 0 else {
            return "0"
        }
        var remaining = value
        var characters: [Character] = []
        while remaining > 0 {
            characters.append(base36Digits[Int(remaining % 36)])
            remaining /= 36
        }
        return String(characters.reversed())
    }

    private static func parseSize36(_ text: String) -> Int64? {
        guard let first = text.first, first != "0", isBase36Character(first) else {
            return nil
        }
        var value: Int64 = 0
        for character in text {
            guard let digit = digitValue(character) else {
                return nil
            }
            if value > (maxSafeSize - Int64(digit)) / 36 {
                return nil
            }
            value = value * 36 + Int64(digit)
        }
        guard value > 0, base36(value) == text else {
            return nil
        }
        return value
    }

    private static func isBase36Character(_ character: Character) -> Bool {
        digitValue(character) != nil
    }

    private static func digitValue(_ character: Character) -> Int? {
        guard let ascii = character.asciiValue else {
            return nil
        }
        return switch ascii {
        case 48 ... 57:
            Int(ascii - 48)
        case 97 ... 122:
            Int(ascii - 87)
        default:
            nil
        }
    }
}
