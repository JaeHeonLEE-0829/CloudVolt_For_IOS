import Foundation

/// 진단 리포트를 만들 때 비밀과 식별자가 새지 않도록 마스킹합니다.
///
/// 비밀번호·토큰 같은 비밀값, Bearer 토큰, `key=value` 형태의 자격 증명,
/// Google Drive fileId로 보이는 긴 문자열, base32hex 암호화 파일명, 이메일,
/// 복구 키트의 비밀번호 줄, 기기 안 경로, 웹 주소의 호스트 뒤, 이미지의 이름과 내용을 가립니다.
/// 평범한 파일 이름이나 검색어는 모양으로 알아볼 수 없으므로 애초에 넘기지 않습니다.
public struct DiagnosticReportBuilder: Sendable {
    /// 마스킹된 자리에 대신 표시하는 문구입니다.
    public static let maskPlaceholder = "[마스킹됨]"

    /// 이 글자로 끝나는 파일은 이미지로 봅니다. 이름과 경로를 로그에 남기지 않습니다.
    private static let imageTrace = #"(?:\.(?:jpe?g|jfif|png|gif|bmp|webp|avif|tiff?|hei[cf]|svg|ico|psd|raw|cr[23]|nef|arw|dng)"#
        + #"(?![\p{L}\p{N}])|data:image/[^\s"')]*)"#

    public init() {}

    /// 텍스트에서 비밀과 식별자를 마스킹해 반환합니다.
    public func maskedText(_ text: String, secrets: [String] = []) -> String {
        var result = text
        // 알려진 비밀값은 가장 먼저, 긴 값부터 지웁니다.
        for secret in secrets.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: secret, with: Self.maskPlaceholder)
        }
        // 이미지 이름에는 공백과 기호가 들어갈 수 있어, 줄의 첫 ": " 뒤부터 확장자까지 모두 가립니다.
        result = Self.replace(
            pattern: "(?im)^((?:(?!\(Self.imageTrace)).)*?: )?.*\(Self.imageTrace)",
            in: result,
            template: "$1\(Self.maskPlaceholder)"
        )
        // 복구 키트 줄과 경로는 값에 공백이 들어갈 수 있어 줄 끝까지 가립니다.
        result = Self.replace(
            pattern: #"(?i)((?:비밀번호|password2?)[^\s:=]*\s*:\s*)[^\n]+"#,
            in: result,
            template: "$1\(Self.maskPlaceholder)"
        )
        result = Self.replace(
            pattern: #"(?:file://|/(?:private/)?var/|/Users/)[^\n]*"#,
            in: result,
            template: Self.maskPlaceholder
        )
        result = Self.replace(
            pattern: #"(?i)(https?://[^/\s?]+)[/?]\S*"#,
            in: result,
            template: "$1/\(Self.maskPlaceholder)"
        )
        result = Self.replace(
            pattern: #"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._\-~+/=]+"#,
            in: result,
            template: "$1 \(Self.maskPlaceholder)"
        )
        // Authorization: Bearer [마스킹됨]처럼 이미 가려진 값은 건드리지 않습니다.
        let credentialKeys = "password2?|passwd|pwd|access_token|refresh_token|id_token|token"
            + "|client_secret|secret|api[_-]?key|authorization|cookie"
        result = Self.replace(
            pattern: #"(?i)\b(\#(credentialKeys))(\s*[:=]\s*)("[^"]*"|'[^']*'|(?!Bearer\b|Basic\b)[^\s,;]+)"#,
            in: result,
            template: "$1$2\(Self.maskPlaceholder)"
        )
        result = Self.replace(
            pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
            in: result,
            template: Self.maskPlaceholder
        )
        result = Self.maskLongTokens(in: result)
        return result
    }

    /// 한국어 헤더를 붙인 진단 리포트를 만듭니다. 모든 값은 마스킹을 거칩니다.
    public func makeReport(
        appVersion: String,
        osVersion: String,
        indexState: String,
        transferSummary: String,
        extraLines: [String] = [],
        secrets: [String] = []
    ) -> String {
        var lines = [
            "CloudVault 진단 리포트",
            "앱 버전: \(appVersion)",
            "OS 버전: \(osVersion)",
            "색인 상태: \(indexState)",
            "전송 요약: \(transferSummary)",
        ]
        if !extraLines.isEmpty {
            lines.append("추가 정보:")
            lines.append(contentsOf: extraLines.map { "- \($0)" })
        }
        lines.append("※ 비밀번호, 토큰, 파일 식별자는 자동으로 가려졌습니다.")
        return maskedText(lines.joined(separator: "\n"), secrets: secrets)
    }

    private static func replace(pattern: String, in text: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    /// Drive fileId와 base32hex 암호화 파일명으로 보이는 긴 토큰을 가립니다.
    private static func maskLongTokens(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"[A-Za-z0-9_\-]{20,}"#) else {
            return text
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var result = ""
        var cursor = 0
        for match in matches {
            let token = nsText.substring(with: match.range)
            result += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += isSensitiveToken(token) ? maskPlaceholder : token
            cursor = match.range.location + match.range.length
        }
        result += nsText.substring(from: cursor)
        return result
    }

    private static func isSensitiveToken(_ token: String) -> Bool {
        let hasDigit = token.contains(where: \.isNumber)
        let hasLetter = token.contains(where: \.isLetter)
        // base32hex(0-9, a-v) 소문자만으로 된 긴 문자열은 암호화 파일명으로 봅니다.
        let isBase32Hex = token.allSatisfy { character in
            character.isNumber || ("a" ... "v").contains(character)
        }
        if isBase32Hex, hasDigit, hasLetter {
            return true
        }
        // Drive fileId는 보통 25자 이상이며 숫자와 문자가 섞여 있습니다.
        return token.count >= 25 && hasDigit && hasLetter
    }
}
