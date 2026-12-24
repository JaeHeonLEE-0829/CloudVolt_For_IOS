import Foundation

/// 앱이 익스텐션에 알려 주는 숨긴 항목입니다.
///
/// 파일 앱의 위치 고르기와 공유 화면의 폴더 고르기에서도 숨긴 것이 보이지 않게 합니다.
/// App Group `SharedState`에만 두고 Drive에는 올리지 않습니다.
public struct PublishedHiddenItems: Codable, Equatable, Sendable {
    public static let fileName = "hidden-items.json"

    public var ids: Set<String>
    public var folderPaths: [String]

    public init(ids: Set<String> = [], folderPaths: [String] = []) {
        self.ids = ids
        self.folderPaths = folderPaths.map(\.precomposedStringWithCanonicalMapping)
    }

    /// 게시한 파일을 읽습니다. 아직 게시한 적이 없으면 비어 있습니다.
    public static func load(from container: URL?) -> Self {
        guard let container,
              let data = try? Data(contentsOf: container.appendingPathComponent("SharedState/\(fileName)")),
              let items = try? JSONDecoder().decode(Self.self, from: data)
        else {
            return Self()
        }
        return items
    }

    /// 숨긴 폴더이거나 그 안의 경로인지 여부입니다.
    public func containsFolder(_ path: String) -> Bool {
        let path = path.precomposedStringWithCanonicalMapping
        return folderPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
