import Foundation
import VaultCore

/// 공유 폴더 피커가 보여줄 폴더 목록의 출처입니다.
///
/// - 최근 사용 폴더: 이 익스텐션에서 폴더를 고를 때마다 App Group
///   기본값에 기록합니다.
/// - 보관함 폴더 스냅샷: 메인 앱이 App Group 컨테이너
///   `SharedState/folder-snapshot.json`에 게시한 폴더 경로 목록입니다.
///   파일이 없거나 읽지 못하면 빈 목록으로 취급합니다(루트·최근 폴더·
///   직접 입력만으로 피커가 동작합니다).
///
/// 스냅샷 JSON 형식은 메인 앱(`AppExtensionIntegration`)과 공유하는
/// 계약입니다: `{ "folders": ["/사진", "/문서/영수증"], "updatedAt": ... }`
/// 경로는 NFC 정규화된 보관함 절대 경로이며 루트(`/`)는 포함하지 않습니다.
enum ShareFolderCatalog {
    /// 마지막 업로드 폴더를 기억하는 App Group 기본값 키입니다.
    static let lastFolderDefaultsKey = "share.lastUploadFolderPath"
    /// 최근 사용 폴더 목록 키입니다(최신순).
    static let recentFoldersDefaultsKey = "share.recentUploadFolderPaths"
    /// 최근 폴더로 기억할 최대 개수입니다.
    static let maximumRecentFolderCount = 8

    private static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: AppGroup.identifier)
    }

    // MARK: - 경로 정규화·표시

    /// 폴더 경로를 NFC 정규화하고 `/`로 시작하게 맞춥니다. 비면 루트입니다.
    static func normalizedFolderPath(_ rawValue: String?) -> String {
        let trimmed = (rawValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let segments = trimmed.split(separator: "/").map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return segments.isEmpty ? "/" : "/" + segments.joined(separator: "/")
    }

    /// 피커·버튼에 보여줄 폴더 이름입니다.
    static func displayName(forFolderPath path: String) -> String {
        let normalized = normalizedFolderPath(path)
        return normalized == "/" ? "보관함 루트" : normalized
    }

    // MARK: - 마지막·최근 폴더

    static func lastUploadFolderPath() -> String {
        let path = normalizedFolderPath(sharedDefaults?.string(forKey: lastFolderDefaultsKey))
        return hiddenItems.containsFolder(path) ? "/" : path
    }

    /// 앱에서 숨긴 폴더는 고르는 화면에도 보이지 않게 합니다.
    private static var hiddenItems: PublishedHiddenItems {
        PublishedHiddenItems.load(from: AppGroup.containerURL)
    }

    static func recentFolderPaths() -> [String] {
        let stored = sharedDefaults?.stringArray(forKey: recentFoldersDefaultsKey) ?? []
        let hidden = hiddenItems
        var seen: Set<String> = []
        return stored.map(normalizedFolderPath).filter { path in
            path != "/" && !hidden.containsFolder(path) && seen.insert(path).inserted
        }
    }

    /// 폴더를 골랐을 때 마지막 폴더와 최근 목록을 갱신합니다.
    static func rememberUploadFolderPath(_ path: String) {
        let normalized = normalizedFolderPath(path)
        sharedDefaults?.set(normalized, forKey: lastFolderDefaultsKey)
        guard normalized != "/" else { return }
        var recent = recentFolderPaths().filter { $0 != normalized }
        recent.insert(normalized, at: 0)
        sharedDefaults?.set(
            Array(recent.prefix(maximumRecentFolderCount)),
            forKey: recentFoldersDefaultsKey
        )
    }

    // MARK: - 보관함 폴더 스냅샷

    private struct FolderSnapshot: Decodable {
        var folders: [String]
    }

    /// 메인 앱이 게시한 보관함 폴더 경로 목록입니다(없으면 빈 배열).
    static func snapshotFolderPaths() -> [String] {
        guard let containerURL = AppGroup.containerURL else {
            return []
        }
        let snapshotURL = containerURL
            .appendingPathComponent("SharedState", isDirectory: true)
            .appendingPathComponent("folder-snapshot.json")
        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = try? JSONDecoder().decode(FolderSnapshot.self, from: data)
        else {
            return []
        }
        let hidden = hiddenItems
        var seen: Set<String> = []
        return snapshot.folders.map(normalizedFolderPath)
            .filter { $0 != "/" && !hidden.containsFolder($0) && seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - 인증 상태 힌트

    private struct AuthState: Decodable {
        var isAuthenticated: Bool
    }

    /// 메인 앱이 게시한 인증 상태입니다. 게시된 적이 없으면 `nil`입니다.
    ///
    /// 큐 적재 자체는 인증 여부와 무관하게 허용하고, 안내 문구에만 씁니다.
    static func publishedAuthState() -> Bool? {
        guard let containerURL = AppGroup.containerURL else {
            return nil
        }
        let stateURL = containerURL
            .appendingPathComponent("SharedState", isDirectory: true)
            .appendingPathComponent("auth-state.json")
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(AuthState.self, from: data)
        else {
            return nil
        }
        return state.isAuthenticated
    }
}
