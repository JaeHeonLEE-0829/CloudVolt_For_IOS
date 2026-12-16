import Foundation

/// 앱 버전 비교용 값입니다(이슈 #6).
///
/// `v1.2.3`, `1.2`, `1.2.3+45` 같은 표기를 받아 숫자 구성 요소만
/// 비교합니다. 접미사(`-beta` 등)는 순서 판정에서 제외하므로,
/// 정식 릴리즈 태그(`v*`)에만 쓰는 것을 전제합니다.
public struct AppVersion: Sendable, Equatable, Comparable, CustomStringConvertible {
    public var components: [Int]

    public init(components: [Int]) {
        self.components = components.isEmpty ? [0] : components
    }

    /// 버전 문자열을 해석합니다. 숫자가 없으면 `nil`입니다.
    public init?(parsing text: String) {
        var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("v") || candidate.hasPrefix("V") {
            candidate.removeFirst()
        }
        // 빌드 메타데이터와 사전 릴리즈 접미사는 비교에서 제외합니다.
        let core = candidate
            .split(separator: "+", maxSplits: 1)
            .first
            .map(String.init) ?? candidate
        let numeric = core
            .split(separator: "-", maxSplits: 1)
            .first
            .map(String.init) ?? core
        let parts = numeric.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var parsed: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0 else { return nil }
            parsed.append(value)
        }
        self.init(components: parsed)
    }

    public var description: String {
        components.map(String.init).joined(separator: ".")
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0 ..< count {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right {
                return left < right
            }
        }
        return false
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

/// GitHub 릴리즈에서 읽은 최신 버전 정보입니다.
public struct LatestReleaseInfo: Sendable, Equatable {
    public var version: AppVersion
    public var tagName: String
    public var htmlURL: String?
    public var publishedAt: Date?

    public init(
        version: AppVersion,
        tagName: String,
        htmlURL: String? = nil,
        publishedAt: Date? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
    }

    /// GitHub `GET /repos/{owner}/{repo}/releases/latest` 응답을 해석합니다.
    ///
    /// 계정 정보 없이 공개 릴리즈만 읽는 것을 전제합니다.
    /// 태그를 버전으로 해석할 수 없으면 `nil`입니다.
    public static func parseGitHubReleaseJSON(_ data: Data) -> LatestReleaseInfo? {
        guard let payload = try? JSONDecoder().decode(
                  GitHubReleasePayload.self,
                  from: data
              ),
              let version = AppVersion(parsing: payload.tagName)
        else {
            return nil
        }
        var publishedAt: Date?
        if let text = payload.publishedAt {
            publishedAt = ISO8601DateFormatter().date(from: text)
        }
        return LatestReleaseInfo(
            version: version,
            tagName: payload.tagName,
            htmlURL: payload.htmlURL,
            publishedAt: publishedAt
        )
    }
}

/// 새 버전 확인 결과입니다. 앱이 직접 내려받아 설치하지는 않습니다.
public enum UpdateAvailability: Sendable, Equatable {
    case upToDate
    case updateAvailable(LatestReleaseInfo)
    case unknown
}

/// 새 버전 확인 주기·판정 정책입니다.
///
/// 확인은 하루 한 번 이하로 제한하고, 실패해도 조용히 넘어가는
/// 것은 호출 쪽(앱 계층) 책임입니다.
public struct UpdateCheckPolicy: Sendable {
    /// 확인 최소 간격(초)입니다. 기본 하루입니다.
    public var minimumInterval: TimeInterval

    public init(minimumInterval: TimeInterval = 86_400) {
        self.minimumInterval = minimumInterval
    }

    /// 지금 확인해도 되는지 판정합니다.
    public func shouldCheck(lastCheckedAt: Date?, now: Date = Date()) -> Bool {
        guard let lastCheckedAt else { return true }
        return now.timeIntervalSince(lastCheckedAt) >= minimumInterval
    }

    /// 현재 버전과 최신 릴리즈를 비교합니다.
    public func evaluate(
        currentVersion: AppVersion?,
        latest: LatestReleaseInfo?
    ) -> UpdateAvailability {
        guard let currentVersion, let latest else { return .unknown }
        return latest.version > currentVersion
            ? .updateAvailable(latest)
            : .upToDate
    }
}

/// GitHub 릴리즈 응답 해석용 내부 모델입니다.
private struct GitHubReleasePayload: Decodable {
    var tagName: String
    var htmlURL: String?
    var publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case publishedAt = "published_at"
    }
}

/// 앱 화면과 진단 리포트에 보여 줄 버전 정보입니다.
public struct AppBuildInfo: Equatable, Sendable {
    public var version: String
    public var build: String
    public var commit: String?

    public init(version: String, build: String, commit: String?) {
        self.version = version
        self.build = build
        self.commit = commit
    }

    /// Info.plist 값으로 만듭니다. 비었거나 치환되지 않은 값은 걸러 냅니다.
    public init(infoDictionary: [String: Any]?) {
        func value(_ key: String) -> String? {
            guard let text = infoDictionary?[key] as? String else {
                return nil
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("$(") {
                return nil
            }
            return trimmed
        }
        self.init(
            version: value("CFBundleShortVersionString") ?? "알 수 없음",
            build: value("CFBundleVersion") ?? "알 수 없음",
            commit: value("CloudVaultGitCommit")
        )
    }

    /// 예: "0.2.5 (빌드 8, 커밋 1a2b3c4)"
    public var displayText: String {
        if let commit {
            return "\(version) (빌드 \(build), 커밋 \(commit))"
        }
        return "\(version) (빌드 \(build))"
    }
}
