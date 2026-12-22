// swiftlint:disable file_length
import DriveClient
import Foundation
import UIKit
import UniformTypeIdentifiers
import VaultAppleAdapters
import VaultCore
import VaultCrypto
import VaultMedia
import VaultUI

/// 앱 계층 통합 오류입니다. 비밀값·Drive 식별자는 담지 않습니다.
enum AppServiceError: Error, LocalizedError {
    case notConnected
    case vaultFolderNotFound
    case destinationSelectionCancelled
    case destinationPickerUnavailable
    /// 재서명 설치 등으로 Keychain의 Client ID를 읽지 못한 경우입니다.
    case missingClientID
    /// 재서명 설치 등으로 Keychain의 보관함 비밀번호를 읽지 못한 경우입니다.
    case missingVaultPassword
    /// 저장된 보관함 비밀번호로 보관함 이름을 하나도 풀지 못한 경우입니다(#12).
    case vaultPasswordMismatch
    /// 내려받을 파일보다 기기 여유 공간이 적은 경우입니다.
    case insufficientStorage
    /// 고른 항목 일부를 가져오지 못해 나머지만 올리는 경우입니다.
    case someUploadsUnavailable(Int)

    /// 진단 로그용 안정 식별자입니다(이슈 #28). 비밀값은 담지 않습니다.
    var diagnosticSummary: String {
        switch self {
        case .notConnected:
            "notConnected"
        case .vaultFolderNotFound:
            "vaultFolderNotFound"
        case .destinationSelectionCancelled:
            "destinationSelectionCancelled"
        case .destinationPickerUnavailable:
            "destinationPickerUnavailable"
        case .missingClientID:
            "missingClientID"
        case .missingVaultPassword:
            "missingVaultPassword"
        case .vaultPasswordMismatch:
            "vaultPasswordMismatch"
        case .insufficientStorage:
            "insufficientStorage"
        case .someUploadsUnavailable:
            "someUploadsUnavailable"
        }
    }

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "아직 Google 계정과 보관함이 연결되지 않았어요. 초기 설정을 먼저 마쳐 주세요."
        case .missingClientID:
            "저장된 Google 로그인 정보를 찾지 못했어요. 초기 설정을 다시 진행해 주세요."
        case .missingVaultPassword:
            "저장된 보관함 비밀번호를 찾지 못했어요. 초기 설정을 다시 진행해 주세요."
        case .vaultPasswordMismatch:
            "보관함은 찾았지만 저장된 비밀번호로 폴더 이름을 하나도 풀지 못했어요. "
                + "더보기 > 연결 설정에서 로그아웃한 뒤 '복구 키트로 복원'으로 다시 설정해 주세요. 보관함 파일은 그대로 있어요."
        case .insufficientStorage:
            "기기 저장 공간이 부족해서 내려받을 수 없어요."
        case let .someUploadsUnavailable(count):
            "고른 항목 중 \(count)개는 가져오지 못해 올리지 않았어요. 나머지는 전송 탭에서 확인해 주세요."
        case .vaultFolderNotFound:
            "보관함에서 해당 폴더를 찾지 못했어요. 목록을 새로고침한 뒤 다시 시도해 주세요."
        case .destinationSelectionCancelled:
            "백업할 폴더를 고르지 않아 백업을 시작하지 않았어요."
        case .destinationPickerUnavailable:
            "폴더 선택 화면을 열지 못했어요. 잠시 후 다시 시도해 주세요."
        }
    }
}

/// Drive API 요청에 함께 쓰는 HTTP 세션입니다.
///
/// `URLSession.shared`는 iOS에서 호스트당 연결이 4개로 묶여, 1MB 블록을 8개까지
/// 미리 받는 동영상 스트리밍과 8구간 병렬 내려받기가 줄을 섭니다. 연결 한도를
/// 넓혀 주고, 응답은 디스크 캐시에 남기지 않습니다.
enum DriveHTTPSession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()
}

/// 공유 Keychain·Drive·VaultMedia·구독 알림·복호화 백업을 앱 루트와
/// 화면 경계(`SetupActions`·`BrowserActions`·`SafetyActions`·
/// `PlaybackCacheSettingsActions`)에 연결하는 통합 지점입니다.
///
/// - 토큰·Client ID·보관함 비밀번호는 공유 Keychain 그룹
///   (`$(AppIdentifierPrefix)local.cloudvault`, entitlement 첫 그룹이라
///   기본 그룹)에서 읽고 씁니다. File Provider 익스텐션이 같은
///   서비스(`local.cloudvault`)·키(`vault.password` 등)로 읽습니다.
/// - 서비스 객체(썸네일·구독 코디네이터·백업 러너)는 캐시하고,
///   설정 완료·로그아웃 때 `invalidateCaches()`로 비웁니다.
@MainActor
final class AppServiceIntegration {
    private let secretStore = KeychainSecretStore()
    let playbackCacheStore = PlaybackCacheStore.makeDefault()

    private var cachedThumbnailService: VideoThumbnailService?
    private var cachedMediaProvider: DriveMediaDataProvider?
    private var cachedSubscriptionCoordinator: SubscriptionAlertCoordinator?
    private var notificationDelegate: SubscriptionNotificationDelegate?
    private var cachedBackupRunner: DecryptedBackupDestinationRunner?
    private var cachedBackupService: DecryptedVaultBackupService?
    private var folderPickerPresenter: FolderPickerPresenter?
    var cachedBrowserService: DriveVaultBrowserService?
    var cachedNameIndex: VaultNameIndex?
    var cachedIndexSynchronizer: VaultIndexSynchronizer?
    var cachedTransferEngineBox: TransferEngineBox?
    /// 로그아웃할 때 이전 계정의 파일 이름을 비울 화면들입니다.
    var searchViewModel: SearchViewModel?
    var trashViewModel: TrashViewModel?
    /// 미디어 뷰어가 지금 쓰는 재생 프록시 서버입니다.
    /// 동영상을 열어도 듣던 음악이 끊기지 않도록 종류별로 하나씩 둡니다.
    var cachedStreamServers: [VaultFileKind: LoopbackStreamServer] = [:]
    /// 미디어 뷰어가 만들고 있는 QuickLook 임시 파일 작업입니다.
    var previewFileTask: (itemID: String, task: Task<URL, Error>)?
    /// 이번 실행에서 활동 로그에 남긴 썸네일 실패 건수입니다.
    var loggedThumbnailFailureCount = 0

    // MARK: - 연결 상태·클라이언트 구성

    /// Client ID와 토큰이 모두 저장돼 있는지 여부입니다.
    func isConnected() async -> Bool {
        let clientID = try? await secretStore.secret(forKey: KeychainKey.googleOAuthClientID)
        let tokenSet = try? await secretStore.secret(forKey: KeychainKey.googleOAuthTokenSet)
        return clientID?.isEmpty == false && tokenSet?.isEmpty == false
    }

    /// 저장된 Client ID로 Drive 클라이언트를 만듭니다.
    /// 토큰 갱신은 `KeychainOAuthTokenStore`가 맡습니다.
    func makeDriveClient() async throws -> DriveClient {
        try await Self.makeDriveClient(secretStore: secretStore)
    }

    /// 저장된 Client ID로 Drive 클라이언트를 만듭니다(정적 버전).
    ///
    /// `@Sendable` 클로저가 `self`를 캡처하지 않고도 클라이언트를
    /// 만들 수 있도록 분리했습니다.
    nonisolated static func makeDriveClient(
        secretStore: KeychainSecretStore
    ) async throws -> DriveClient {
        guard let clientID = try await secretStore.secret(
            forKey: KeychainKey.googleOAuthClientID
        ), !clientID.isEmpty else {
            throw AppServiceError.missingClientID
        }
        let configuration = GoogleOAuthConfiguration(clientID: clientID)
        return DriveClient(
            configuration: DriveClientConfiguration(
                vaultFolderName: VaultCoreModule.defaultVaultFolderName
            ),
            tokenProvider: KeychainOAuthTokenStore(configuration: configuration),
            transport: URLSessionDriveHTTPTransport(session: DriveHTTPSession.shared),
            onFailure: { AppActivityLog.logDriveFailure($0) }
        )
    }

    /// 공유 Keychain의 보관함 비밀번호로 암복호화 코어를 만듭니다.
    func makeCrypt() async throws -> VaultCrypt {
        try await Self.makeCrypt(secretStore: secretStore)
    }

    /// 공유 Keychain의 보관함 비밀번호로 암복호화 코어를 만듭니다(정적 버전).
    nonisolated static func makeCrypt(
        secretStore: KeychainSecretStore
    ) async throws -> VaultCrypt {
        guard let password = try await secretStore.secret(
            forKey: KeychainKey.vaultPassword
        ), !password.isEmpty else {
            throw AppServiceError.missingVaultPassword
        }
        let password2 = try await secretStore.secret(
            forKey: KeychainKey.vaultPassword2
        ) ?? ""
        return await VaultCryptCache.shared.crypt(password: password, password2: password2)
    }

    /// 설정 완료 시 보관함 비밀번호를 공유 Keychain에 저장합니다.
    ///
    /// 키 이름은 File Provider 팩토리(`FileProviderKeychain`)와 같은
    /// `vault.password`/`vault.password2`입니다(`KeychainKey` 상수).
    /// 이미 있는 보관함이 이 비밀번호로 열리지 않으면 저장하지 않습니다.
    func saveVaultPasswords(password: String, password2: String) async throws {
        try await requireVaultOpens(with: VaultCrypt(password: password, password2: password2))
        try await secretStore.setSecret(password, forKey: KeychainKey.vaultPassword)
        try await secretStore.setSecret(password2, forKey: KeychainKey.vaultPassword2)
        invalidateCaches()
    }

    /// 보관함 맨 위 이름이 풀리는지 읽기만 해서 확인합니다.
    /// 보관함 폴더가 없거나 비어 있으면 새 보관함이므로 통과합니다.
    private func requireVaultOpens(with crypt: VaultCrypt) async throws {
        let listing = try await DriveVaultListing(client: makeDriveClient(), crypt: crypt)
        do {
            _ = try await listing.directItems(folderID: listing.rootFolderID(), path: VaultPath.root)
        } catch AppServiceError.vaultFolderNotFound {
            return
        } catch AppServiceError.vaultPasswordMismatch {
            throw SetupActionError.vaultPasswordMismatch
        }
    }

    /// 캐시된 서비스 객체를 비웁니다(설정 완료·로그아웃 시).
    func invalidateCaches() {
        cachedThumbnailService = nil
        cachedMediaProvider = nil
        cachedSubscriptionCoordinator = nil
        cachedBackupRunner = nil
        cachedBackupService = nil
        // 화면이 앱 시작 때 받은 객체를 계속 쓰므로, 새로 만들지 않고 안을 비웁니다.
        let browserService = cachedBrowserService
        Task { await browserService?.reset() }
        invalidateMediaViewerState()
        // 전송 화면이 같은 상자를 계속 보므로 상자는 두고 엔진만 새로 만들게 합니다.
        let transferEngineBox = cachedTransferEngineBox
        Task {
            await VaultCryptCache.shared.clear()
            await transferEngineBox?.reset()
        }
    }

    /// App Group `SharedState` 디렉터리입니다.
    func sharedStateDirectory() -> URL {
        AppSharedStorage.container.appendingPathComponent("SharedState", isDirectory: true)
    }

    // MARK: - 로그아웃

    /// 로그아웃 전체 흐름입니다.
    ///
    /// 인증 상태를 먼저 내려 File Provider가 즉시 거절하게 한 뒤,
    /// 구독 알림을 지우고 공유 Keychain 비밀값(토큰·Client ID·
    /// Client Secret·보관함 비밀번호)을 모두 삭제합니다.
    func performLogout(extensionIntegration: AppExtensionIntegration) async throws {
        await cachedBackupRunner?.cancel()
        await extensionIntegration.handleLogout()
        if let coordinator = cachedSubscriptionCoordinator {
            try? await coordinator.clear()
        }
        var firstError: Error?
        for key in KeychainKey.all {
            do {
                try await secretStore.setSecret(nil, forKey: key)
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }
        // 색인에는 파일 이름이 들어 있으므로 기기에 남기지 않습니다.
        await cachedIndexSynchronizer?.stop()
        try? await nameIndex()?.clear()
        await searchViewModel?.reset()
        trashViewModel?.reset()
        invalidateCaches()
        // 다음에 로그인하는 계정이 이전 보관함의 썸네일·재생 블록을 보지 않도록 지웁니다.
        await AppThumbnailCache.shared.removeAll()
        _ = try? await playbackCacheStore.clear()
        try? FileManager.default.removeItem(at: transferQueueURL().appendingPathExtension("damaged"))
        if let firstError {
            throw firstError
        }
    }

    // MARK: - 탐색기 썸네일·다운로드 위치

    // 탐색기·검색·휴지통·전송 실연동 액션은
    // `AppVaultBrowserIntegration.swift`가 맡습니다.

    func mediaProvider() async throws -> DriveMediaDataProvider {
        if let cachedMediaProvider {
            return cachedMediaProvider
        }
        let provider = try await DriveMediaDataProvider(
            client: makeDriveClient(),
            crypt: makeCrypt()
        )
        cachedMediaProvider = provider
        return provider
    }

    /// 썸네일과 스트리밍이 함께 쓰는 블록 캐시입니다. 메모리 캐시 아래에
    /// 설정 화면의 재생 캐시(`PlaybackCacheStore`)를 2차 계층으로 둡니다.
    func thumbnailService() async throws -> VideoThumbnailService {
        if let cachedThumbnailService {
            return cachedThumbnailService
        }
        let provider = try await BlockCachingMediaDataProvider(
            base: mediaProvider(),
            diskCache: playbackCacheStore
        )
        let service = VideoThumbnailService(blockCachingProvider: provider)
        cachedThumbnailService = service
        return service
    }

    /// 최근 다운로드 위치를 파일 앱에서 엽니다.
    ///
    /// 로컬 경로가 실제로 있을 때만 `shareddocuments://`로 파일 앱에
    /// 해당 폴더를 보여줍니다. 파일이면 부모 폴더를 엽니다.
    func openDownloadLocation(_ record: RecentDownloadRecord) -> Bool {
        guard let localPath = record.localPath, !localPath.isEmpty else {
            return false
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: localPath,
            isDirectory: &isDirectory
        ) else {
            return false
        }
        // 앱의 최상위 폴더 주소는 파일 앱이 무시하므로 그 안의 파일은 직접 엽니다.
        let parentPath = (localPath as NSString).deletingLastPathComponent
        let opensItem = isDirectory.boolValue || parentPath == URL.documentsDirectory.path
        let path = opensItem ? localPath : parentPath
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        guard let url = URL(string: "shareddocuments://\(encodedPath)") else {
            return false
        }
        UIApplication.shared.open(url)
        return true
    }

    // MARK: - 재생 캐시 설정

    /// 재생 캐시 설정 화면 경계입니다. 실저장소 상태로 응답합니다.
    func makePlaybackCacheActions() -> PlaybackCacheSettingsActions {
        let store = playbackCacheStore
        return PlaybackCacheSettingsActions(
            loadStatus: {
                try await Self.cacheSnapshot(from: store.status())
            },
            updateCapacity: { capacity in
                try await Self.cacheSnapshot(from: store.updateCapacity(capacity))
            },
            updateExpiry: { expiry in
                try await Self.cacheSnapshot(from: store.updateExpiry(expiry))
            },
            clear: { [weak self] in
                if let self {
                    await clearPlaybackCache(store: store)
                } else {
                    _ = try await store.clear()
                }
                return try await Self.cacheSnapshot(from: store.status())
            }
        )
    }

    /// 재생 캐시 비우기입니다. 메모리 블록 캐시가 있으면 함께 비웁니다.
    ///
    /// 디스크 캐시의 `clear()`는 옛 캐시 폴더를 옆 이름으로 옮겨(순간 이동) 새 빈 폴더를
    /// 만들고 옛 폴더 삭제는 전용 백그라운드 큐에 맡기므로, 버튼을 누른 화면은
    /// 파일 수와 상관없이 바로 돌아옵니다.
    private func clearPlaybackCache(store: PlaybackCacheStore) async {
        if let provider = cachedThumbnailService?.blockCachingProvider {
            await provider.removeAllCachedBlocks()
        } else {
            _ = try? await store.clear()
        }
    }

    private nonisolated static func cacheSnapshot(
        from status: PlaybackCacheStatus
    ) -> PlaybackCacheSettingsSnapshot {
        PlaybackCacheSettingsSnapshot(
            capacity: status.capacity,
            expiry: status.expiry,
            usedBytes: status.usedByteCount,
            locationText: status.locationText,
            freeSpaceText: status.freeSpaceText
        )
    }
}

// MARK: - 저장된 연결 정보 점검

/// 공유 Keychain에 연결 정보가 실제로 남아 있는지 확인한 결과입니다.
enum StoredCredentialState: Equatable {
    /// Client ID·토큰·보관함 비밀번호가 모두 있습니다.
    case present
    /// 하나 이상이 Keychain에 없습니다(조회 자체는 성공했습니다).
    case missing
    /// Keychain 조회가 실패했습니다(OSStatus, 알 수 없으면 `nil`).
    case unreadable(status: Int32?)
}

extension AppServiceIntegration {
    /// 인증 상태 파일과 별개로 Keychain에 연결 정보가 남아 있는지 확인합니다.
    ///
    /// 다른 도구로 다시 서명해 덮어 설치하면(예: Sideloadly 뒤 AltStore)
    /// 인증 상태 파일은 "연결됨"으로 남아 있는데 Keychain 항목은 읽히지
    /// 않을 수 있습니다. 조회 오류는 기기 잠금처럼 일시적일 수 있어
    /// "없음"과 구분해 돌려줍니다. 값 자체는 어디에도 남기지 않습니다.
    func storedCredentialState() async -> StoredCredentialState {
        let requiredKeys = [
            KeychainKey.googleOAuthClientID,
            KeychainKey.googleOAuthTokenSet,
            KeychainKey.vaultPassword,
        ]
        do {
            for key in requiredKeys {
                guard let value = try await secretStore.secret(forKey: key),
                      !value.isEmpty
                else {
                    return .missing
                }
            }
            return .present
        } catch let KeychainError.unexpectedStatus(status, _) {
            return .unreadable(status: status)
        } catch {
            return .unreadable(status: nil)
        }
    }
}

// MARK: - 구독 알림

extension AppServiceIntegration {
    /// 구독 알림 코디네이터입니다(캐시됨).
    ///
    /// 상태는 Drive `about.get` 용량으로 판정합니다. Google One
    /// 종료일은 Drive API가 알려 주지 않아, 설정 화면에서 입력받아
    /// 기록에 저장한 종료일을 주입합니다.
    func subscriptionCoordinator() async throws -> SubscriptionAlertCoordinator {
        if let cachedSubscriptionCoordinator {
            return cachedSubscriptionCoordinator
        }
        let recordStore = FileSubscriptionAlertRecordStore(
            directory: sharedStateDirectory()
        )
        let coordinator = try await SubscriptionAlertCoordinator(
            provider: DriveSubscriptionStateProvider(
                client: makeDriveClient(),
                expiryDateProvider: {
                    await (try? recordStore.loadRecord())??.expiryDate
                }
            ),
            store: recordStore,
            scheduler: makeSubscriptionNotificationScheduler()
        )
        cachedSubscriptionCoordinator = coordinator
        return coordinator
    }

    /// 알림 델리게이트를 설치합니다. 앱 시작 시 한 번 호출하세요.
    ///
    /// "내일 다시 알림"은 코디네이터 스누즈로, 본문 탭은 `onOpen`으로
    /// 연결합니다. 델리게이트 객체는 이 통합 객체가 보관합니다.
    func installNotificationDelegate(onOpen: @escaping @MainActor @Sendable () -> Void) {
        guard notificationDelegate == nil else { return }
        let delegate = SubscriptionNotificationDelegate(
            onSnoozeTomorrow: { [weak self] in
                guard let self else { return }
                _ = try? await subscriptionCoordinator().snoozeTomorrow()
            },
            onOpen: {
                await onOpen()
            }
        )
        delegate.install()
        notificationDelegate = delegate
    }

    /// 구독 상태를 조회해 알림 예약을 갱신합니다.
    ///
    /// 앱 시작·포그라운드 복귀·설정 완료 시 호출하세요. 미연결이거나
    /// 조회에 실패하면 조용히 넘어갑니다(다음 기회에 다시 시도).
    func refreshSubscriptionAlerts() async {
        guard await isConnected() else { return }
        _ = try? await subscriptionCoordinator().refresh()
    }

    /// 알림 권한을 요청합니다. 설정 완료 직후처럼 맥락이 있을 때만
    /// 호출하세요.
    func requestNotificationAuthorization() async {
        _ = try? await subscriptionCoordinator().requestAuthorization()
    }

    /// 안전장치 화면용 구독 상태 표시 모델입니다.
    func loadSubscriptionStatus() async throws -> SafetySubscriptionStatus {
        let recordStore = FileSubscriptionAlertRecordStore(
            directory: sharedStateDirectory()
        )
        let record = try await recordStore.loadRecord()
        let provider = try await DriveSubscriptionStateProvider(
            client: makeDriveClient(),
            expiryDateProvider: { record?.expiryDate }
        )
        let state = try await provider.currentSubscriptionState()
        // 스누즈 중에도 화면에는 미뤄 둔 알림과 재알림 시각을 함께
        // 보여주므로, 표시용 판정은 스누즈를 빼고 평가합니다.
        let alert = SubscriptionMonitor().evaluate(state: state, now: Date())
        return SafetySubscriptionStatus(
            alert: alert,
            endsAt: state.expiryDate,
            usedBytes: state.usedQuotaBytes,
            totalBytes: state.totalQuotaBytes == Int64.max ? 0 : state.totalQuotaBytes,
            snoozedUntil: record?.snoozedUntil
        )
    }

    /// 구독 알림을 내일 아침 9시로 미루고 재알림 시각을 돌려줍니다.
    func snoozeSubscriptionAlert() async throws -> Date? {
        try await subscriptionCoordinator().snoozeTomorrow()?.nextReminderDate
    }

    /// 사용자가 입력한 Google One 종료일을 저장하고 갱신된 구독
    /// 상태를 돌려줍니다. `nil`이면 종료일을 지웁니다.
    ///
    /// 종료일은 Drive API가 알려 주지 않아 설정 화면에서 직접
    /// 입력받습니다. 연결된 상태에서는 코디네이터가 저장 후 구독
    /// 알림 평가를 다시 실행해 종료 7일 전·종료일 예약을 갱신하고,
    /// 미연결 상태에서도 기록 자체는 저장해 다음 연결 때 반영합니다.
    func saveSubscriptionExpiryDate(
        _ expiryDate: Date?
    ) async throws -> SafetySubscriptionStatus {
        let recordStore = FileSubscriptionAlertRecordStore(
            directory: sharedStateDirectory()
        )
        if await isConnected(), let coordinator = try? await subscriptionCoordinator() {
            if expiryDate != nil {
                await requestNotificationAuthorization()
            }
            _ = try await coordinator.setExpiryDate(expiryDate)
        } else {
            _ = try await recordStore.saveExpiryDate(expiryDate)
        }
        if let status = try? await loadSubscriptionStatus() {
            return status
        }
        // Drive 조회에 실패해도 저장된 종료일 기준으로 화면을 갱신합니다.
        let record = try await recordStore.loadRecord()
        let state = SubscriptionState(
            expiryDate: record?.expiryDate,
            totalQuotaBytes: record?.lastSeenTotalQuotaBytes ?? Int64.max,
            usedQuotaBytes: 0
        )
        return SafetySubscriptionStatus(
            alert: SubscriptionMonitor().evaluate(state: state, now: Date()),
            endsAt: record?.expiryDate,
            snoozedUntil: record?.snoozedUntil
        )
    }
}

// MARK: - 전체 복호화 백업

extension AppServiceIntegration {
    /// 백업 서비스와 목적지 러너를 만듭니다(캐시됨).
    private func backupRunner() async throws -> (
        runner: DecryptedBackupDestinationRunner,
        service: DecryptedVaultBackupService
    ) {
        if let cachedBackupRunner, let cachedBackupService {
            return (cachedBackupRunner, cachedBackupService)
        }
        let client = try await makeDriveClient()
        let crypt = try await makeCrypt()
        let service = DecryptedVaultBackupService(
            engine: DecryptedVaultBackupEngine(
                crypt: crypt,
                sourceProvider: DriveDecryptedBackupCipherSourceProvider(client: client),
                freeBytesProvider: { url in
                    SecurityScopedDestinationAccess.availableCapacityBytes(at: url)
                }
            ),
            listing: DriveVaultListing(client: client, crypt: crypt)
        )
        let runner = DecryptedBackupDestinationRunner(
            service: service,
            store: FileDecryptedBackupDestinationStore(
                directory: sharedStateDirectory()
            )
        )
        cachedBackupRunner = runner
        cachedBackupService = service
        return (runner, service)
    }

    /// 안전장치 화면용 복호화 백업 계획입니다.
    func loadDecryptedBackupPlan() async throws -> SafetyDecryptedBackupPlan {
        let (runner, service) = try await backupRunner()
        let destinationName = (try? runner.savedDestinationDisplayName()) ?? nil
        let destinationDescription = destinationName.map { "선택한 폴더: \($0)" }
            ?? "백업 시작 시 폴더를 골라요"
        do {
            let plan = try await service.plan()
            return SafetyDecryptedBackupPlan(
                itemCount: plan.fileCount + plan.directoryCount,
                totalBytes: plan.totalPlainBytes,
                destinationDescription: destinationDescription
            )
        } catch DecryptedBackupError.emptyPlan {
            return SafetyDecryptedBackupPlan(
                itemCount: 0,
                totalBytes: 0,
                destinationDescription: destinationDescription
            )
        }
    }

    /// 전체 복호화 백업을 실행합니다.
    ///
    /// 저장된 목적지가 없으면 문서 피커로 폴더를 고르게 하고 북마크를
    /// 저장한 뒤 실행합니다. 진행률은 메인 액터 콜백으로 전달합니다.
    func runDecryptedBackup(
        conflictPolicy: TransferConflictPolicy,
        progress: @escaping @MainActor @Sendable (SafetyDecryptedBackupProgress) -> Void
    ) async throws -> SafetyDecryptedBackupResult {
        let (runner, _) = try await backupRunner()
        let savedDestinationName = (try? runner.savedDestinationDisplayName()) ?? nil
        if savedDestinationName == nil {
            let url = try await pickDestinationFolder()
            let didStartAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            try runner.saveDestination(url: url)
        }
        let result = try await runner.run(conflictPolicy: conflictPolicy) { coreProgress in
            await progress(SafetyDecryptedBackupProgress(progress: coreProgress))
        }
        return SafetyDecryptedBackupResult(result: result)
    }

    /// 진행 중인 전체 복호화 백업을 취소합니다.
    func cancelDecryptedBackup() async {
        await cachedBackupRunner?.cancel()
    }

    /// 문서 피커로 저장할 폴더를 고릅니다.
    func pickDestinationFolder(startingAt directory: URL? = nil) async throws -> URL {
        let presenter = FolderPickerPresenter()
        folderPickerPresenter = presenter
        defer { folderPickerPresenter = nil }
        return try await presenter.pickFolder(startingAt: directory)
    }
}

/// 마지막으로 만든 암복호화 코어를 다시 씁니다.
///
/// 키 파생(scrypt)은 일부러 무거운 계산이라, 폴더를 열 때마다 되풀이하면
/// 느려지고 발열이 생깁니다(이슈 #12). 비밀번호가 바뀌면 새로 만듭니다.
actor VaultCryptCache {
    static let shared = VaultCryptCache()

    private var cachedPasswords: [String] = []
    private var cachedCrypt: VaultCrypt?

    func crypt(password: String, password2: String) -> VaultCrypt {
        if let cachedCrypt, cachedPasswords == [password, password2] {
            return cachedCrypt
        }
        let crypt = VaultCrypt(password: password, password2: password2)
        cachedPasswords = [password, password2]
        cachedCrypt = crypt
        return crypt
    }

    func clear() {
        cachedPasswords = []
        cachedCrypt = nil
    }
}

/// 문서 피커로 폴더 하나를 고르는 프레젠터입니다.
@MainActor
final class FolderPickerPresenter: NSObject {
    private var continuation: CheckedContinuation<URL, Error>?

    func pickFolder(startingAt directory: URL?) async throws -> URL {
        guard continuation == nil,
              let presenter = Self.topViewController()
        else {
            throw AppServiceError.destinationPickerUnavailable
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let picker = UIDocumentPickerViewController(
                forOpeningContentTypes: [.folder],
                asCopy: false
            )
            picker.delegate = self
            picker.allowsMultipleSelection = false
            picker.shouldShowFileExtensions = true
            picker.directoryURL = directory
            presenter.present(picker, animated: true)
        }
    }

    private func finish(with result: Result<URL, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let window = scenes
            .flatMap(\.windows)
            .first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

extension FolderPickerPresenter: UIDocumentPickerDelegate {
    nonisolated func documentPicker(
        _: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        let url = urls.first
        Task { @MainActor in
            if let url {
                finish(with: .success(url))
            } else {
                finish(with: .failure(AppServiceError.destinationSelectionCancelled))
            }
        }
    }

    nonisolated func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        Task { @MainActor in
            finish(with: .failure(AppServiceError.destinationSelectionCancelled))
        }
    }
}
