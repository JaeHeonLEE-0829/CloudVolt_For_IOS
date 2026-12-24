import Foundation
import VaultCrypto

/// 공유 시트에 주소만 온 경우, 내려받을 주소와 저장할 이름을 정합니다.
public enum SharedLink {
    private static let fallbackName = "공유한 파일"
    private static let pageTypes: Set<String> = ["text/html", "application/xhtml+xml"]
    /// 파일 형식이 아니라 서버 프로그램이나 웹페이지를 뜻하는 확장자입니다.
    private static let pageExtensions: Set<String> = [
        "php", "asp", "aspx", "ashx", "jsp", "do", "cgi", "html", "htm",
    ]
    /// 서로 바꿔 보내는 일이 흔한 웹 그림 형식입니다. 값이 같으면 같은 형식입니다.
    private static let webImageFormats: [String: String] = [
        "jpg": "jpg", "jpeg": "jpg", "jpe": "jpg", "jfif": "jpg", "pjpeg": "jpg", "png": "png", "apng": "png",
        "gif": "gif", "webp": "webp", "avif": "avif", "bmp": "bmp", "tif": "tif", "tiff": "tif",
        "heic": "heic", "heif": "heic",
    ]

    /// 내려받아 볼 주소입니다. http는 https로 바꾸고, https와 data 말고는 `nil`입니다.
    public static func downloadURL(for url: URL) -> URL? {
        switch url.scheme?.lowercased() {
        case "data":
            return url
        case "http", "https":
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil
            else {
                return nil
            }
            components.scheme = "https"
            if components.port == 80 {
                components.port = nil
            }
            return components.url
        default:
            return nil
        }
    }

    /// 내려받은 응답이 파일이면 저장할 이름, 웹페이지거나 형식을 모르거나 실패한 응답이면 `nil`입니다.
    public static func fileName(
        mimeType: String?,
        statusCode: Int?,
        suggestedName: String?,
        url: URL,
        preferredExtension: String?
    ) -> String? {
        let mime = (mimeType ?? "").prefix { $0 != ";" }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // 204·205는 내용이 없고 206은 일부뿐이라 파일로 보지 않습니다.
        guard mime.contains("/"), !pageTypes.contains(mime), (200 ... 203).contains(statusCode ?? 200) else {
            return nil
        }
        let linkName = sanitizedFileName(lastPathName(of: url), preferredExtension: nil)
        var name = linkName
        // data 주소의 제안 이름은 내용에서 잘라 낸 글자라 쓰지 않습니다.
        if let suggestedName, !isPlaceholder(suggestedName), url.scheme?.lowercased() != "data" {
            name = sanitizedFileName(suggestedName, preferredExtension: nil)
        }
        let preferred = cleanExtension(preferredExtension)
        if let kind = mediaKind(mime) {
            name = mediaName(name, kind: kind, preferred: preferred)
        } else if let (stem, ext) = splitExtension(name) {
            if let preferred, pageExtensions.contains(ext.lowercased()) {
                name = "\(stem).\(preferred)"
            }
        } else if let ext = splitExtension(linkName)?.ext, !pageExtensions.contains(ext.lowercased()) {
            name += ".\(ext)"
        }
        return sanitizedFileName(name, preferredExtension: preferred)
    }

    /// 보관함과 Windows에서 모두 쓸 수 있는 이름으로 다듬습니다. 다시 다듬어도 같습니다.
    public static func sanitizedFileName(_ name: String, preferredExtension: String?) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator:
                scalars.append("_")
            case .format where scalar.value != 0x200D:
                // 글자 방향을 뒤집어 확장자를 속이는 문자 등입니다. 이모지를 잇는 U+200D는 둡니다.
                continue
            default:
                scalars.append(VaultNameValidator.forbiddenCharacters.contains(Character(scalar)) ? "_" : scalar)
            }
        }
        var result = trimmedEnd(VaultNameNormalizer().normalizedName(String(scalars)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty {
            result = fallbackName
        }
        if splitExtension(result) == nil, let preferred = cleanExtension(preferredExtension) {
            result += ".\(preferred)"
        }
        // 줄이면서 뒤가 잘려 예약 이름만 남을 수 있어 한 번 더 봅니다.
        return avoidingReservedName(shortened(avoidingReservedName(result)))
    }

    // MARK: - 내부

    private static func lastPathName(of url: URL) -> String {
        guard url.scheme?.lowercased() != "data" else {
            return ""
        }
        // 해독한 뒤에 나누면 "%2F"가 경로 구분자로 바뀌므로 먼저 나눕니다.
        let last = url.path(percentEncoded: true).split(separator: "/").last.map(String.init) ?? ""
        return last.removingPercentEncoding ?? last
    }

    /// 시스템이 이름을 모를 때 주는 "unknown", "Unknown.jpeg" 같은 이름인지 여부입니다.
    private static func isPlaceholder(_ name: String) -> Bool {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0 != "." }
        return base.isEmpty || base.lowercased() == "unknown"
    }

    private static func mediaKind(_ mime: String) -> VaultFileKind? {
        [("image/", VaultFileKind.image), ("video/", .video), ("audio/", .audio)].first { mime.hasPrefix($0.0) }?.1
    }

    /// 사진·동영상·소리 이름의 확장자를 실제 형식에 맞춥니다.
    private static func mediaName(_ name: String, kind: VaultFileKind, preferred: String?) -> String {
        var name = name
        // "photo.jpg:large", "photo.jpg@webp"처럼 확장자 뒤에 붙은 크기·변환 표시를 뗍니다.
        if let dot = name.lastIndex(of: ".") {
            let tail = name[name.index(after: dot)...]
            let head = tail.prefix(while: isExtensionCharacter)
            if head.endIndex < tail.endIndex, classify(String(head)) == kind {
                name = String(name[..<head.endIndex])
            }
        }
        guard let preferred, let (stem, ext) = splitExtension(name) else {
            return name
        }
        let current = ext.lowercased()
        if current == preferred {
            return name
        }
        if classify(current) == kind {
            guard let currentFormat = webImageFormats[current], let format = webImageFormats[preferred],
                  currentFormat != format
            else {
                return name
            }
            return "\(stem).\(preferred)"
        }
        // 모르는 확장자는 이름의 일부일 수 있어("Hello.World") 지우지 않고 뒤에 붙입니다.
        let isKnown = pageExtensions.contains(current) || classify(current) != .unknown
        return "\(isKnown ? stem : name).\(preferred)"
    }

    private static func classify(_ ext: String) -> VaultFileKind {
        VaultFileKind.classify(name: "a.\(ext)", isDirectory: false)
    }

    private static func isExtensionCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber)
    }

    /// "2401.12345v2"의 뒷부분 같은 번호는 확장자로 보지 않습니다. "7z", "3gp"처럼 아는 것은 예외입니다.
    private static func isRealExtension(_ ext: String) -> Bool {
        guard let first = ext.first, ext.count <= 10, ext.allSatisfy(isExtensionCharacter) else {
            return false
        }
        return first.isLetter || classify(ext) != .unknown
    }

    private static func cleanExtension(_ ext: String?) -> String? {
        guard let clean = ext?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")),
              isRealExtension(clean)
        else {
            return nil
        }
        return clean
    }

    private static func splitExtension(_ name: String) -> (stem: String, ext: String)? {
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else {
            return nil
        }
        let ext = String(name[name.index(after: dot)...])
        return isRealExtension(ext) ? (String(name[..<dot]), ext) : nil
    }

    private static func trimmedEnd(_ text: String) -> String {
        var scalars = text.unicodeScalars[...]
        while let last = scalars.last, last == "." || CharacterSet.whitespacesAndNewlines.contains(last) {
            scalars.removeLast()
        }
        return String(scalars)
    }

    /// Windows는 "con.tar.gz"처럼 첫 마침표 앞만 예약 이름이어도 막습니다.
    private static func avoidingReservedName(_ name: String) -> String {
        let base = name.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty else {
            return name
        }
        do {
            _ = try VaultNameValidator.validatedName(base)
            return name
        } catch {
            return "_" + name
        }
    }

    /// rclone crypt 이름 한도에 맞춰 확장자를 남기고 글자 단위로 줄입니다.
    private static func shortened(_ name: String) -> String {
        guard name.utf8.count > LiteCopyName.maxNameBytes else {
            return name
        }
        let parts = splitExtension(name)
        let suffix = parts.map { ".\($0.ext)" } ?? ""
        var room = LiteCopyName.maxNameBytes - suffix.utf8.count
        let kept = (parts?.stem ?? name).prefix { character in
            room -= character.utf8.count
            return room >= 0
        }
        let stem = trimmedEnd(String(kept))
        return (stem.isEmpty ? fallbackName : stem) + suffix
    }
}
