// swiftlint:disable opening_brace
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

/// 설치 파일 하나의 번호입니다. 버전이 같으면 빌드 번호로 새것을 가립니다.
public struct AppReleaseNumber: Sendable, Equatable, Comparable, CustomStringConvertible {
    /// 여기까지만 되돌릴 수 있습니다. 더 낮으면 숨긴 파일이 다시 보입니다.
    public static let oldestInstallable = AppVersion(components: [1, 0, 26])

    public var version: AppVersion
    /// 모르면 0입니다. 번호를 아는 같은 버전보다 낮게 봅니다.
    public var build: Int

    public init(version: AppVersion, build: Int = 0) {
        self.version = version
        self.build = build
    }

    /// 정식 `v1.0.31`과 시험판 `test-1.0.31-b130`만 받습니다.
    public init?(tag: String) {
        if let match = tag.wholeMatch(of: /v([0-9]+(?:\.[0-9]+){1,2})/),
           let version = AppVersion(parsing: String(match.1))
        {
            self.init(version: version)
        } else if let match = tag.wholeMatch(of: /test-([0-9]+(?:\.[0-9]+){1,2})-b([0-9]+)/),
                  let version = AppVersion(parsing: String(match.1)),
                  let build = Int(match.2)
        {
            self.init(version: version, build: build)
        } else {
            return nil
        }
    }

    public var description: String {
        build > 0 ? "\(version) (빌드 \(build))" : "\(version)"
    }

    public static func < (lhs: AppReleaseNumber, rhs: AppReleaseNumber) -> Bool {
        lhs.version == rhs.version ? lhs.build < rhs.build : lhs.version < rhs.version
    }

    /// 지금 버전에서 이 번호로 내려갈 때 알릴 문구입니다. 내려가는 것이 아니면 `nil`입니다.
    public func downgradeWarning(from current: AppReleaseNumber) -> String? {
        guard self < current else { return nil }
        // 파일 앱과 공유 화면은 1.0.31부터 숨긴 폴더를 가립니다.
        let firstHidingEverywhere = AppVersion(components: [1, 0, 31])
        return version < firstHidingEverywhere
            ? "옛 버전에는 그 뒤에 생긴 기능이 없어요. 숨긴 폴더가 파일 앱과 공유 화면에 다시 보여요."
            : "옛 버전에는 그 뒤에 생긴 기능이 없어요."
    }
}

/// GitHub에 올라온 설치할 수 있는 버전 하나입니다.
public struct AppRelease: Sendable, Equatable, Identifiable {
    private static let repositoryAddress = "https://github.com/JaeHeonLEE-0829/CloudVolt_For_IOS"

    public var tagName: String
    public var number: AppReleaseNumber
    /// 커밋마다 나오는 시험판인지 여부입니다.
    public var isTest: Bool
    public var publishedAt: Date?
    /// 릴리스 본문입니다.
    public var notes: String
    public var ipaURL: URL
    public var ipaBytes: Int64
    public var pageURL: URL

    public var id: String {
        tagName
    }

    /// 예: "1.0.31", "1.0.31 시험판 (빌드 130)"
    public var title: String {
        isTest ? "\(number.version) 시험판 (빌드 \(number.build))" : "\(number.version)"
    }

    /// 시험판을 만든 커밋의 제목입니다. 바뀐 내용의 첫 항목(`- …`, 새것이 먼저)에서 읽습니다.
    public var lastCommit: String? {
        guard isTest else { return nil }
        return notes.split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix("- ") }
            .map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) }
    }

    /// SideStore에 이 버전의 설치를 맡기는 주소입니다.
    public var sideStoreURL: URL? {
        Self.sideStoreInstallURL(downloadAddress: ipaURL.absoluteString)
    }

    /// 내려받을 주소의 `&`, `?`, `%`, 한글이 바깥 주소와 섞이지 않게 모두 인코딩합니다.
    public static func sideStoreInstallURL(downloadAddress: String) -> URL? {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return downloadAddress.addingPercentEncoding(withAllowedCharacters: unreserved)
            .flatMap { URL(string: "sidestore://install?url=\($0)") }
    }

    /// GitHub `GET /repos/{owner}/{repo}/releases` 응답에서 설치할 수 있는 버전을 새것부터 돌려줍니다.
    ///
    /// 초안, 모르는 태그, 이 저장소의 .ipa가 없는 것, 되돌릴 수 없는 옛 버전은 뺍니다.
    /// 응답을 해석할 수 없으면 `nil`입니다.
    public static func parseGitHubReleases(_ data: Data, includesTestReleases: Bool) -> [AppRelease]? {
        guard let payloads = try? JSONDecoder().decode([GitHubReleasePayload].self, from: data) else {
            return nil
        }
        return payloads.compactMap(AppRelease.init(payload:))
            .filter { $0.number.version >= AppReleaseNumber.oldestInstallable }
            .filter { includesTestReleases || !$0.isTest }
            .sorted { $0.number > $1.number }
    }

    private init?(payload: GitHubReleasePayload) {
        let tag = payload.tagName
        let isTest = tag.hasPrefix("test-")
        guard !payload.draft, payload.prerelease == isTest,
              var number = AppReleaseNumber(tag: tag),
              let pageURL = URL(string: "\(Self.repositoryAddress)/releases/tag/\(tag)"),
              let asset = payload.assets.first(where: { asset in
                  asset.name.hasSuffix(".ipa") && !asset.name.contains("/")
                      && asset.address == "\(Self.repositoryAddress)/releases/download/\(tag)/\(asset.name)"
              }),
              let ipaURL = URL(string: asset.address)
        else {
            return nil
        }
        let notes = (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // 정식 태그에는 빌드 번호가 없어 본문 첫 줄 "CloudVault 1.0.31 (127), …"에서 읽습니다.
        if !isTest,
           let match = notes.prefix(while: { !$0.isNewline }).firstMatch(of: /\(([0-9]+)\)/),
           let build = Int(match.1)
        {
            number.build = build
        }
        tagName = tag
        self.number = number
        self.isTest = isTest
        publishedAt = payload.publishedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
        self.notes = notes
        self.ipaURL = ipaURL
        ipaBytes = asset.size
        self.pageURL = pageURL
    }
}

/// 새 버전 확인 결과입니다. 설치는 SideStore가 합니다.
public enum UpdateAvailability: Sendable, Equatable {
    case upToDate
    case updateAvailable(AppReleaseNumber)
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
        current: AppReleaseNumber?,
        latest: AppReleaseNumber?
    ) -> UpdateAvailability {
        guard let current, let latest else { return .unknown }
        return latest > current
            ? .updateAvailable(latest)
            : .upToDate
    }
}

/// GitHub 릴리즈 응답 해석용 내부 모델입니다.
private struct GitHubReleasePayload: Decodable {
    var tagName: String
    var draft: Bool
    var prerelease: Bool
    var publishedAt: String?
    var body: String?
    var assets: [GitHubAssetPayload]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, prerelease, body, assets
        case publishedAt = "published_at"
    }
}

/// 릴리즈에 붙은 파일 하나입니다.
private struct GitHubAssetPayload: Decodable {
    var name: String
    var size: Int64
    var address: String

    enum CodingKeys: String, CodingKey {
        case name, size
        case address = "browser_download_url"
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

    /// 새 버전과 비교할 번호입니다. 버전을 모르면 `nil`입니다.
    public var releaseNumber: AppReleaseNumber? {
        AppVersion(parsing: version).map { AppReleaseNumber(version: $0, build: Int(build) ?? 0) }
    }

    /// 예: "0.2.5 (빌드 8, 커밋 1a2b3c4)"
    public var displayText: String {
        if let commit {
            return "\(version) (빌드 \(build), 커밋 \(commit))"
        }
        return "\(version) (빌드 \(build))"
    }
}

// swiftlint:enable opening_brace
