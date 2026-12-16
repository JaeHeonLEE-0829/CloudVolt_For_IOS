import Foundation
import Observation
import VaultAppleAdapters
import VaultCore

/// 메인 앱과 익스텐션(File Provider·Share·위젯) 사이의 통합 경계입니다.
///
/// - 인증 상태: 비밀값 없이 `isAuthenticated`와 보관함 폴더 이름만
///   App Group `SharedState/auth-state.json`에 게시합니다. File Provider
///   익스텐션은 이 상태와 공유 Keychain(토큰·보관함 비밀번호)을 함께
///   확인해 제공자를 만들지 결정합니다.
/// - 도메인: 인증이 끝나면 `파일` 앱 도메인을 등록하고, 로그아웃하면
///   해제합니다.
/// - 폴더 스냅샷: 보관함 폴더 경로 목록을
///   `SharedState/folder-snapshot.json`에 게시해 Share 폴더 피커가
///   목록으로 보여줄 수 있게 합니다.
/// - 전송 표시: Live Activity·백그라운드 예약 코디네이터를 보유합니다.
///   전송 엔진 스냅샷이 바뀔 때 `applyTransferSnapshot`을 호출하세요.
@MainActor
@Observable
final class AppExtensionIntegration {
    /// 현재 인증 상태입니다. 앱 루트는 이 값으로 초기 설정 화면과
    /// 보관함 화면을 전환합니다(로그아웃하면 자동으로 돌아갑니다).
    private(set) var isAuthenticated = false

    @ObservationIgnored
    private let domainRegistrar = FileProviderDomainRegistrar()
    @ObservationIgnored
    private let transferCoordinator = TransferLiveActivityCoordinator()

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
    /// 보관함 비밀번호는 공유 Keychain 그룹에 저장돼 있어야
    /// File Provider가 실제로 동작합니다.
    func handleSetupCompleted(
        vaultFolderName: String = VaultCoreModule.defaultVaultFolderName
    ) async {
        publishAuthState(isAuthenticated: true, vaultFolderName: vaultFolderName)
        isAuthenticated = true
        try? await domainRegistrar.registerDomain()
    }

    /// 로그아웃·연결 해제 시 호출합니다.
    ///
    /// 인증 상태를 내리고 도메인을 해제합니다. Keychain 비밀값 삭제는
    /// 호출하는 쪽(로그아웃 흐름)이 함께 수행해야 합니다. 상태만
    /// 내려도 File Provider는 즉시 `notAuthenticated`로 거절합니다.
    func handleLogout() async {
        publishAuthState(
            isAuthenticated: false,
            vaultFolderName: VaultCoreModule.defaultVaultFolderName
        )
        publishFolderSnapshot([])
        isAuthenticated = false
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

    private static func normalizedFolderPath(_ rawValue: String) -> String {
        let trimmed = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let segments = trimmed.split(separator: "/").map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return segments.isEmpty ? "/" : "/" + segments.joined(separator: "/")
    }

    // MARK: - 전송 Live Activity

    /// 전송 큐 스냅샷을 Live Activity와 백그라운드 예약에 반영합니다.
    func applyTransferSnapshot(
        _ snapshot: TransferQueueSnapshot,
        etaSeconds: TimeInterval? = nil
    ) async {
        await transferCoordinator.apply(snapshot: snapshot, etaSeconds: etaSeconds)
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
