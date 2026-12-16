import Foundation

/// 앱과 공유 익스텐션이 함께 쓰는 App Group입니다.
public enum AppGroup {
    /// SideStore는 다시 서명하며 그룹 이름 뒤에 팀 ID를 붙이므로, 서명 정보에 적힌 실제 이름을 씁니다.
    public static let identifier: String = {
        let base = VaultCoreModule.appGroupIdentifier
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let profile = try? Data(contentsOf: url)
        else {
            return base
        }
        return identifiers(inProfile: profile).first { $0.hasPrefix(base) } ?? base
    }()

    /// 공용 폴더입니다. 설치한 서명에 App Group이 없으면 `nil`입니다.
    public static var containerURL: URL? {
        #if canImport(Darwin)
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
        #else
            nil
        #endif
    }

    /// 프로비저닝 프로파일은 서명된 자료 안에 plist가 그대로 들어 있습니다.
    static func identifiers(inProfile data: Data) -> [String] {
        guard let start = data.range(of: Data("<?xml".utf8))?.lowerBound,
              let end = data.range(of: Data("</plist>".utf8), in: start ..< data.endIndex)?.upperBound,
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start ..< end),
                  format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else {
            return []
        }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
}
