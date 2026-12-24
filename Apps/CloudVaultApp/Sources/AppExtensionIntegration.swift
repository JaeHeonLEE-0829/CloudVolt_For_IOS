import Foundation
import Observation
import VaultAppleAdapters
import VaultCore

/// 메인 앱과 익스텐션(File Provider·Share·위젯) 사이의 통합 경계입니다.
///
/// - 인증 상태: 비밀값 없이 `isAuthenticated`와 보관함 폴더 이름만
///   App Group `SharedState/auth-state.json`에 게시합니다. File Provider
///   익스텐션은 이 상태와 Keychain 사본(토큰·보관함 비밀번호)을 함께
///   확인해 제공자를 만들지 결정합니다.
/// - Keychain 사본: SideStore 설치본에는 앱과 익스텐션이 함께 쓰는 그룹이
///   App Group뿐이라, 연결 정보를 그 그룹에 다른 서비스 이름으로 복사해 둡니다.
/// - 도메인: 인증이 끝나면 `파일` 앱 도메인을 등록하고, 로그아웃하면
///   해제합니다.
/// - 폴더 스냅샷: 보관함 폴더 경로 목록을
///   `SharedState/folder-snapshot.json`에 게시해 Share 폴더 피커가
///   목록으로 보여줄 수 있게 합니다.
@MainActor
@Observable
final class AppExtensionIntegration {
    /// 현재 인증 상태입니다. 앱 루트는 이 값으로 초기 설정 화면과
    /// 보관함 화면을 전환합니다(로그아웃하면 자동으로 돌아갑니다).
    private(set) var isAuthenticated = false

    @ObservationIgnored
    private let domainRegistrar = FileProviderDomainRegistrar()

    /// 서비스·그룹은 익스텐션의 `FileProviderKeychain`과 같아야 합니다.
    @ObservationIgnored
    private let extensionSecretStore = KeychainSecretStore(
        service: "local.cloudvault.extension",
        accessGroup: AppGroup.identifier
    )

    /// 게시할 인증 상태입니다. 비밀값은 절대 담지 않습니다.
    private struct AuthState: Codable {
        var isAuthenticated: Bool
        var vaultFolderName: String
        var updatedAt: Date
    }

    /// 게시할 보관함 폴더 스냅샷입니다.
    private struct FolderSnapshot: Codable {
        var folders: [String]
        var updatedAt: Date
    }

    // MARK: - 인증 상태·도메인

    /// 앱 실행 시 이전 인증 상태를 복원합니다.
    ///
    /// 게시된 상태가 인증 완료이면 도메인 등록을 다시 보장합니다
    /// (이미 등록돼 있으면 아무 일도 하지 않습니다).
    func restoreOnLaunch() async {
        guard publishedAuthState()?.isAuthenticated == true else {
            isAuthenticated = false
            return
        }
        isAuthenticated = true
        syncExtensionSecrets()
        // 공유 익스텐션이 보는 공용 폴더에도 지금 상태를 둡니다.
        publishAuthState(
            isAuthenticated: true,
            vaultFolderName: publishedAuthState()?.vaultFolderName ?? VaultCoreModule.defaultVaultFolderName
        )
        try? await domainRegistrar.registerDomain()
    }

    /// 로그인·보관함 열기가 끝났을 때 호출합니다.
    ///
    /// 인증 상태를 게시하고 `파일` 앱 도메인을 등록합니다. 토큰과
    /// 보관함 비밀번호는 이미 앱 Keychain에 저장돼 있어야
    /// 익스텐션용 사본이 만들어집니다.
    func handleSetupCompleted(
        vaultFolderName: String = VaultCoreModule.defaultVaultFolderName
    ) async {
        publishAuthState(isAuthenticated: true, vaultFolderName: vaultFolderName)
        isAuthenticated = true
        syncExtensionSecrets()
        try? await domainRegistrar.registerDomain()
    }

    /// 로그아웃·연결 해제 시 호출합니다.
    ///
    /// 인증 상태를 내리고 익스텐션용 Keychain 사본을 지운 뒤 도메인을
    /// 해제합니다. 앱의 Keychain 비밀값 삭제는 호출하는 쪽(로그아웃 흐름)이
    /// 함께 수행해야 합니다. 상태만 내려도 File Provider는 즉시 `notAuthenticated`로 거절합니다.
    func handleLogout() async {
        publishAuthState(
            isAuthenticated: false,
            vaultFolderName: VaultCoreModule.defaultVaultFolderName
        )
        publishFolderSnapshot([])
        isAuthenticated = false
        removeExtensionSecrets()
        try? await domainRegistrar.unregisterDomain()
    }

    /// 현재 게시된 인증 상태입니다(없으면 `nil`).
    func publishedAuthState() -> (isAuthenticated: Bool, vaultFolderName: String)? {
        guard let data = try? Data(contentsOf: sharedStateURL(fileName: "auth-state.json")),
              let state = try? JSONDecoder().decode(AuthState.self, from: data)
        else {
            return nil
        }
        return (state.isAuthenticated, state.vaultFolderName)
    }

    private func publishAuthState(isAuthenticated: Bool, vaultFolderName: String) {
        let state = AuthState(
            isAuthenticated: isAuthenticated,
            vaultFolderName: vaultFolderName,
            updatedAt: Date()
        )
        writeSharedState(state, fileName: "auth-state.json")
    }

    // MARK: - 익스텐션용 Keychain 사본

    /// 앱의 연결 정보를 익스텐션용 사본에 맞춥니다. 앱의 원래 항목은 읽기만 합니다.
    ///
    /// 중간에 로그아웃이 끼어들어 지운 사본이 되살아나지 않게 기다림 없이 한 번에 합니다.
    func syncExtensionSecrets() {
        guard isAuthenticated, AppGroup.containerURL != nil else { return }
        let source = KeychainSecretStore()
        do {
            // 하나라도 읽지 못하면 사본을 건드리지 않게 먼저 모두 읽습니다.
            let secrets = try KeychainKey.all.map { key in
                try (key: key, value: source.secretValue(forKey: key))
            }
            for secret in secrets {
                guard try extensionSecretStore.secretValue(forKey: secret.key) != secret.value else { continue }
                if let value = secret.value {
                    try extensionSecretStore.setSecretValue(value, forKey: secret.key)
                } else {
                    try extensionSecretStore.deleteSecret(forKey: secret.key)
                }
            }
        } catch {
            AppActivityLog.logFailure(category: .auth, action: "익스텐션용 연결 정보 복사", error: error)
        }
    }

    private func removeExtensionSecrets() {
        guard AppGroup.containerURL != nil else { return }
        for key in KeychainKey.all {
            do {
                try extensionSecretStore.deleteSecret(forKey: key)
            } catch {
                AppActivityLog.logFailure(category: .auth, action: "익스텐션용 연결 정보 삭제", error: error)
            }
        }
    }

    // MARK: - 폴더 스냅샷

    /// 보관함 폴더 경로 목록을 게시합니다.
    ///
    /// 경로는 NFC 정규화된 절대 경로(`/사진/2026`)이며 루트(`/`)는
    /// 제외합니다. 탐색기가 실제 폴더 목록을 알게 될 때(목록 로드·
    /// 폴더 생성/삭제 후) 호출하세요.
    func publishFolderSnapshot(_ folderPaths: [String]) {
        var seen: Set<String> = []
        let folders = folderPaths
            .map(Self.normalizedFolderPath)
            .filter { $0 != "/" && seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        writeSharedState(
            FolderSnapshot(folders: folders, updatedAt: Date()),
            fileName: "folder-snapshot.json"
        )
    }

    /// 숨긴 항목을 익스텐션에 알립니다. 파일 앱에는 숨긴 것을 거두고 다시 드러난 것을 읽게 합니다.
    func publishHiddenItems(_ items: PublishedHiddenItems) {
        let previous = PublishedHiddenItems.load(from: AppGroup.containerURL)
        writeSharedState(items, fileName: PublishedHiddenItems.fileName)
        guard items.ids != previous.ids else { return }
        FilesAppSignal.send(reimports: !previous.ids.isSubset(of: items.ids))
    }

    private static func normalizedFolderPath(_ rawValue: String) -> String {
        let trimmed = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let segments = trimmed.split(separator: "/").map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return segments.isEmpty ? "/" : "/" + segments.joined(separator: "/")
    }

    // MARK: - App Group 파일

    private func sharedStateURL(fileName: String) -> URL {
        AppSharedStorage.container
            .appendingPathComponent("SharedState", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    private func writeSharedState(_ value: some Encodable, fileName: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        var urls = [sharedStateURL(fileName: fileName)]
        // 앱 상태는 원래 자리에 두고, 익스텐션이 읽을 사본만 공용 폴더에 둡니다.
        if let group = AppGroup.containerURL {
            urls.append(group.appendingPathComponent("SharedState/\(fileName)"))
        }
        for url in urls {
            // 게시 실패는 치명적이지 않습니다. 익스텐션은 이전 상태(또는
            // 인증 전 상태)로 동작하고, 다음 인증 변화 때 다시 게시합니다.
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        }
    }
}
