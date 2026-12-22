import Foundation
import VaultCore
@testable import VaultUI
import XCTest

// swiftlint:disable type_body_length
/// PiP 반복·항목 전환·자가 복구에서 `MediaViewModel`이 이전 세션 콜백을 거절하고
/// 현재 항목과 타임라인을 지키는지 확인하는 경계 테스트입니다.
@MainActor
final class MediaViewModelPiPTests: XCTestCase {
    private func item(id: String, name: String) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: 1_000,
            path: "/\(name)"
        )
    }

    private func streamingActions() -> MediaActions {
        MediaActions(streamURL: { item in
            URL(string: "http://127.0.0.1:9/\(item.id).mp4")
        })
    }

    func testPlaybackTokenRejectsCallbacksFromPreviousItem() async throws {
        let actions = streamingActions()
        let viewModel = MediaViewModel(actions: actions)
        let items = [
            item(id: "videoA", name: "가.mp4"),
            item(id: "videoB", name: "나.mp4"),
        ]
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        let tokenA = viewModel.playbackToken
        XCTAssertEqual(tokenA?.itemID, "videoA")
        XCTAssertNotNil(tokenA)

        XCTAssertTrue(try viewModel.reportDuration(100, token: XCTUnwrap(tokenA)))
        viewModel.togglePlay()
        XCTAssertTrue(try viewModel.syncPlaybackPosition(42, token: XCTUnwrap(tokenA)))
        XCTAssertEqual(viewModel.position, 42, accuracy: 0.001)

        // 다른 영상으로 넘기면 이전 영상의 콜백(시간·길이·재생 여부·오류)은 모두 거절됩니다.
        viewModel.goTo(itemID: "videoB")
        await viewModel.loadCurrentContent()
        let tokenB = viewModel.playbackToken
        XCTAssertEqual(tokenB?.itemID, "videoB")
        XCTAssertNotEqual(tokenA?.generation, tokenB?.generation)

        XCTAssertFalse(try viewModel.syncPlaybackPosition(88, token: XCTUnwrap(tokenA)))
        XCTAssertFalse(try viewModel.syncPlaybackState(isPlaying: true, token: XCTUnwrap(tokenA)))
        XCTAssertFalse(try viewModel.reportDuration(999, token: XCTUnwrap(tokenA)))
        XCTAssertFalse(try viewModel.reportPlaybackFailure(errorDomain: "NSURLErrorDomain", errorCode: -1, token: XCTUnwrap(tokenA)))
        XCTAssertEqual(viewModel.position, 0, accuracy: 0.001)
        XCTAssertEqual(viewModel.duration, 0, accuracy: 0.001)
        XCTAssertFalse(viewModel.isPlaying)

        // 새 영상의 콜백은 정상 반영됩니다.
        XCTAssertTrue(try viewModel.reportDuration(120, token: XCTUnwrap(tokenB)))
        XCTAssertTrue(try viewModel.syncPlaybackPosition(7, token: XCTUnwrap(tokenB)))
        XCTAssertEqual(viewModel.position, 7, accuracy: 0.001)
        XCTAssertEqual(viewModel.duration, 120, accuracy: 0.001)
    }

    func testRecoverPlaybackRenewsSessionAndKeepsItemAndPosition() async throws {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = [
            item(id: "videoA", name: "가.mp4"),
            item(id: "videoB", name: "나.mp4"),
        ]
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        let before = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(120, token: before)
        viewModel.togglePlay()
        viewModel.syncPlaybackPosition(42, token: before)

        // 플랜 B: 재생 중 항목·위치·재생 여부는 유지하고 세대만 새로 엽니다.
        let recovered = viewModel.recoverPlayback()
        XCTAssertEqual(recovered?.itemID, "videoA")
        XCTAssertGreaterThan(recovered?.generation ?? 0, before.generation)
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        XCTAssertEqual(viewModel.position, 42, accuracy: 0.001)
        XCTAssertTrue(viewModel.isPlaying)
        XCTAssertEqual(viewModel.recoveryCount, 1)
        XCTAssertEqual(viewModel.lastRecoveryReason, .userRequested)
        XCTAssertNotNil(viewModel.recoveryNotice)

        // 이전 세대 콜백은 거절되고 새 세대 콜백만 반영됩니다.
        XCTAssertFalse(viewModel.syncPlaybackPosition(5, token: before))
        XCTAssertTrue(try viewModel.syncPlaybackPosition(43, token: XCTUnwrap(recovered)))
        XCTAssertEqual(viewModel.position, 43, accuracy: 0.001)

        viewModel.dismissRecoveryNotice()
        XCTAssertNil(viewModel.recoveryNotice)
    }

    func testSelfHealRebindAndResyncRequireCurrentToken() async throws {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = [item(id: "videoA", name: "가.mp4")]
        viewModel.open(item: items[0], in: items)
        await viewModel.loadCurrentContent()
        let token = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(100, token: token)
        viewModel.syncPlaybackPosition(10, token: token)

        // 비정상 위치는 길이 안으로 보정해 자가 복구합니다.
        XCTAssertTrue(viewModel.resyncPlayback(to: 250, reason: .outOfRangeTime, token: token))
        XCTAssertEqual(viewModel.position, 100, accuracy: 0.001)
        XCTAssertEqual(viewModel.selfHealCount, 1)
        XCTAssertEqual(viewModel.lastRecoveryReason, .outOfRangeTime)

        // 다른 세션 토큰으로는 자가 복구를 요청할 수 없습니다.
        let stale = PlaybackSessionToken(itemID: token.itemID, generation: token.generation - 1)
        XCTAssertFalse(viewModel.resyncPlayback(to: 1, reason: .restoreJump, token: stale))
        XCTAssertNil(viewModel.rebindPlayback(reason: .restoreJump, token: stale))

        // 재바인딩은 새 세대를 열고 복구 횟수를 올립니다.
        let rebound = viewModel.rebindPlayback(reason: .restoreJump, token: token)
        XCTAssertNotNil(rebound)
        XCTAssertNotEqual(rebound?.generation, token.generation)
        XCTAssertEqual(viewModel.recoveryCount, 1)
        XCTAssertEqual(viewModel.selfHealCount, 2)
        XCTAssertEqual(viewModel.lastRecoveryReason, .restoreJump)
        // 이미 지난 토큰으로는 다시 재바인딩할 수 없습니다.
        XCTAssertNil(viewModel.rebindPlayback(reason: .itemMismatch, token: token))
    }

    func testPiPSafeModePersistsInPreferences() throws {
        let suiteName = "cloudvault.tests.pipSafeMode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let first = MediaViewModel(defaults: defaults)
        XCTAssertFalse(first.preferences.pipSafeMode)
        first.setPiPSafeMode(true)
        XCTAssertTrue(first.preferences.pipSafeMode)

        let restored = MediaViewModel(defaults: defaults)
        XCTAssertTrue(restored.preferences.pipSafeMode)
        restored.setPiPSafeMode(false)
        XCTAssertFalse(MediaViewModel(defaults: defaults).preferences.pipSafeMode)
    }

    // MARK: - 갤러리 선택 값 문(작은 화면으로 내릴 때 다른 영상으로 바뀌지 않음)

    private func galleryItems() -> [VaultBrowserItem] {
        [
            item(id: "photo", name: "사진.jpg"),
            item(id: "videoA", name: "IMG_9730.MOV"),
            item(id: "videoB", name: "IMG_9731.MOV"),
            item(id: "videoC", name: "IMG_9732.MOV"),
        ]
    }

    func testGallerySelectionWithoutUserSwipeIsRejected() async throws {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = galleryItems()
        viewModel.open(item: items[1], in: items)
        await viewModel.loadCurrentContent()
        let tokenA = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(30, token: tokenA)
        viewModel.togglePlay()
        viewModel.syncPlaybackPosition(12, token: tokenA)

        // 사용자 쓸기 없이(문이 닫혀 있을 때) 오는 선택 값 변화는 모두 버립니다.
        let now = Date()
        XCTAssertFalse(viewModel.gallerySelectionChanged(to: "videoB", now: now))
        XCTAssertFalse(viewModel.gallerySelectionChanged(to: "videoC", now: now))
        XCTAssertFalse(viewModel.gallerySelectionChanged(to: "photo", now: now))
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        XCTAssertEqual(viewModel.playbackToken, tokenA)
        XCTAssertEqual(viewModel.position, 12, accuracy: 0.001)
        XCTAssertTrue(viewModel.isPlaying)

        // 작은 화면으로 내리면 문을 닫고, 화면이 사라지며 오는 이웃 선택 값도 받지 않습니다.
        viewModel.minimize()
        XCTAssertTrue(viewModel.isMiniPlayer)
        viewModel.armGallerySwipe(.next, now: now)
        XCTAssertFalse(viewModel.gallerySwipeGate.isArmed)
        XCTAssertFalse(viewModel.gallerySelectionChanged(to: "videoB", now: now.addingTimeInterval(0.1)))
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        XCTAssertEqual(viewModel.position, 12, accuracy: 0.001)

        // 다시 키우면 사용자가 실제로 페이지를 쓴 방향의 이웃으로만 넘어갑니다.
        viewModel.expand()
        let later = now.addingTimeInterval(5)
        viewModel.armGallerySwipe(.next, now: later)
        XCTAssertTrue(viewModel.gallerySwipeGate.isArmed)
        // 반대 방향·먼 페이지는 받지 않습니다.
        XCTAssertFalse(viewModel.gallerySelectionChanged(to: "photo", now: later.addingTimeInterval(0.1)))
        XCTAssertFalse(viewModel.gallerySelectionChanged(to: "videoC", now: later.addingTimeInterval(0.1)))
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        // 같은 방향의 바로 이웃 한 번만 받습니다.
        XCTAssertTrue(viewModel.gallerySelectionChanged(to: "videoB", now: later.addingTimeInterval(0.2)))
        XCTAssertEqual(viewModel.currentItem?.id, "videoB")
        XCTAssertNotEqual(viewModel.playbackToken, tokenA)
        // 문은 소비되어 같은 값이 다시 와도 받지 않습니다.
        XCTAssertFalse(viewModel.gallerySelectionChanged(to: "videoC", now: later.addingTimeInterval(0.3)))
        XCTAssertEqual(viewModel.currentItem?.id, "videoB")
    }

    func testRepeatedMinimizeAndExpandCyclesKeepCurrentVideo() async throws {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = galleryItems()
        viewModel.open(item: items[2], in: items)
        await viewModel.loadCurrentContent()
        let token = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(31, token: token)
        viewModel.togglePlay()
        var now = Date()

        for cycle in 0 ..< 3 {
            viewModel.syncPlaybackPosition(4 + Double(cycle), token: token)
            viewModel.minimize()
            // 프레임워크가 되돌려 쓰는 이웃 선택 값들을 흉내 냅니다.
            for target in ["videoA", "videoC", "photo"] {
                XCTAssertFalse(viewModel.gallerySelectionChanged(to: target, now: now), "cycle \(cycle)")
            }
            XCTAssertEqual(viewModel.currentItem?.id, "videoB")
            XCTAssertEqual(viewModel.playbackToken, token)
            viewModel.expand()
            now = now.addingTimeInterval(1)
            XCTAssertEqual(viewModel.currentItem?.id, "videoB")
            XCTAssertTrue(viewModel.isPlaying)
        }
        XCTAssertEqual(viewModel.currentItem?.id, "videoB")
        XCTAssertEqual(viewModel.playbackToken, token)
    }

    // MARK: - 화면 전환 위치 인계·자동 재생·같은 스트림 재사용

    func testHandoffPositionRequiresCurrentTokenAndDoesNotPlayNext() async throws {
        let actions = MediaActions(streamURL: { item in
            URL(string: "http://127.0.0.1:9/\(item.id).mp4")
        })
        let viewModel = MediaViewModel(actions: actions)
        let items = galleryItems()
        viewModel.open(item: items[1], in: items)
        await viewModel.loadCurrentContent()
        let token = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(20, token: token)
        viewModel.setEndBehavior(.playNext)
        viewModel.togglePlay()

        // 실제 플레이어 위치를 정확히 옮겨 적습니다.
        XCTAssertTrue(viewModel.handoffPosition(7.37, token: token))
        XCTAssertEqual(viewModel.position, 7.37, accuracy: 0.001)
        // 길이를 넘는 값은 길이 안으로 맞춥니다.
        XCTAssertTrue(viewModel.handoffPosition(200, token: token))
        XCTAssertEqual(viewModel.position, 20, accuracy: 0.001)
        // 끝에 닿은 위치를 옮겨 적어도 다음 영상으로 넘어가지 않습니다(인계는 전환일 뿐입니다).
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        XCTAssertTrue(viewModel.isPlaying)

        // 다른 세션 토큰은 거절합니다.
        let stale = PlaybackSessionToken(itemID: token.itemID, generation: token.generation - 1)
        XCTAssertFalse(viewModel.handoffPosition(3, token: stale))
        XCTAssertEqual(viewModel.position, 20, accuracy: 0.001)
    }

    func testAutoPlayRunsOnlyOncePerItemNotOnSurfaceChange() {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = galleryItems()
        viewModel.open(item: items[1], in: items)
        // 새 항목을 열면 처음 한 번 자동 재생을 소비합니다.
        XCTAssertTrue(viewModel.consumeAutoPlay())
        XCTAssertFalse(viewModel.consumeAutoPlay())
        // 작은 화면↔뷰어 전환에서는 다시 자동 재생을 켜지 않습니다(멈춰 둔 상태 유지).
        viewModel.minimize()
        XCTAssertFalse(viewModel.consumeAutoPlay())
        viewModel.expand()
        XCTAssertFalse(viewModel.consumeAutoPlay())
        // 다른 항목으로 넘어가면 다시 자동 재생합니다.
        viewModel.goTo(itemID: "videoB")
        XCTAssertTrue(viewModel.consumeAutoPlay())
    }

    func testSameStreamIsReusedWhenViewerReappears() async throws {
        let counter = StreamURLCounter()
        let actions = MediaActions(streamURL: { item in
            counter.record(item.id)
            return URL(string: "http://127.0.0.1:9/\(item.id)-\(counter.count).mp4")
        })
        let viewModel = MediaViewModel(actions: actions)
        let items = galleryItems()
        viewModel.open(item: items[1], in: items)
        await viewModel.loadCurrentContent()
        let url = try XCTUnwrap(viewModel.currentStreamURL)
        let token = try XCTUnwrap(viewModel.playbackToken)
        viewModel.minimize()
        viewModel.expand()
        // 뷰어가 다시 나타나 내용을 다시 불러와도 같은 항목·화질의 스트림은 새로 만들지 않습니다.
        await viewModel.loadCurrentContent()
        XCTAssertEqual(counter.count, 1)
        XCTAssertEqual(viewModel.currentStreamURL, url)
        XCTAssertEqual(viewModel.playbackToken, token)
        // 다른 영상으로 넘어가면 새 주소를 받습니다.
        viewModel.goTo(itemID: "videoB")
        await viewModel.loadCurrentContent()
        XCTAssertEqual(counter.count, 2)
        XCTAssertNotEqual(viewModel.currentStreamURL, url)
    }

    // MARK: - 터치 음량·음소거

    func testVolumeAndMutePersistAndApplyToPreferences() throws {
        let suiteName = "cloudvault.tests.volume.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let viewModel = MediaViewModel(defaults: defaults)
        XCTAssertEqual(viewModel.volume, 1, accuracy: 0.0001)
        XCTAssertFalse(viewModel.isMuted)

        viewModel.setVolume(0.45, persist: false)
        XCTAssertEqual(viewModel.volume, 0.45, accuracy: 0.0001)
        viewModel.setVolume(0.45)
        // 저장한 음량은 새 뷰 모델이 다시 읽습니다.
        XCTAssertEqual(MediaViewModel(defaults: defaults).volume, 0.45, accuracy: 0.0001)

        viewModel.toggleMute()
        XCTAssertTrue(viewModel.isMuted)
        // 볼륨을 올리면 음소거도 풀립니다.
        viewModel.setVolume(0.8)
        XCTAssertFalse(viewModel.isMuted)
        XCTAssertEqual(viewModel.volume, 0.8, accuracy: 0.0001)
        // 범위 밖 값과 숫자가 아닌 값은 안전하게 맞춥니다.
        viewModel.setVolume(4)
        XCTAssertEqual(viewModel.volume, 1, accuracy: 0.0001)
        viewModel.setVolume(-1)
        XCTAssertEqual(viewModel.volume, 0, accuracy: 0.0001)
        viewModel.setVolume(.nan)
        XCTAssertEqual(viewModel.volume, 1, accuracy: 0.0001)

        // 다른 항목을 열면 음소거는 풀립니다.
        viewModel.setMuted(true)
        let items = galleryItems()
        viewModel.open(item: items[1], in: items)
        XCTAssertFalse(viewModel.isMuted)
    }

    // MARK: - 단일 플레이어 소유와 한 페이지 갤러리

    // swiftlint:disable:next function_body_length
    func testFiveMiniAndExpandCyclesKeepSameEnginePlayerItemAndTimeline() async throws {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = galleryItems()
        // 이웃에 다른 영상 둘과 사진이 있는 목록에서 가운데 영상을 엽니다.
        viewModel.open(item: items[1], in: items)
        await viewModel.loadCurrentContent()
        let token = try XCTUnwrap(viewModel.playbackToken)
        viewModel.reportDuration(40, token: token)
        viewModel.togglePlay()
        // 뷰어 화면이 나타나 같은 주소로 준비를 요청합니다.
        let engineID = ObjectIdentifier(viewModel.streamPlayer)
        let url = try XCTUnwrap(viewModel.currentStreamURL)
        let teardownBaseline = viewModel.streamPlayer.teardownCount
        #if !canImport(AVKit)
            // Linux 스텁에서는 실제 AVPlayer 대신 같은 주소면 같은 객체 ID를 유지하는 가상 플레이어로
            // 뷰어·작은 화면이 나타날 때의 준비 요청을 그대로 흉내 냅니다.
            viewModel.streamPlayer.schedulePrepare(
                url: viewModel.currentStreamURL,
                viewModel: viewModel,
                allowsFallback: true
            )
            let playerID = try XCTUnwrap(viewModel.streamPlayer.playerObjectID)
        #endif

        for cycle in 0 ..< 5 {
            let position = 3 + Double(cycle) * 2
            viewModel.syncPlaybackPosition(position, token: token)
            viewModel.minimize()
            // 작은 화면이 나타나며 같은 주소로 준비를 다시 요청합니다.
            #if !canImport(AVKit)
                viewModel.streamPlayer.schedulePrepare(
                    url: viewModel.currentStreamURL,
                    viewModel: viewModel,
                    allowsFallback: true
                )
            #endif
            XCTAssertEqual(viewModel.currentItem?.id, "videoA", "cycle \(cycle)")
            XCTAssertEqual(ObjectIdentifier(viewModel.streamPlayer), engineID, "cycle \(cycle)")
            XCTAssertEqual(viewModel.streamPlayer.teardownCount, teardownBaseline, "cycle \(cycle) mini")
            XCTAssertEqual(viewModel.playbackToken, token, "cycle \(cycle) mini")
            XCTAssertEqual(viewModel.currentStreamURL, url, "cycle \(cycle) mini")
            XCTAssertEqual(viewModel.position, position, accuracy: 0.001, "cycle \(cycle) mini")
            XCTAssertEqual(viewModel.duration, 40, accuracy: 0.001, "cycle \(cycle) mini")
            XCTAssertTrue(viewModel.isPlaying, "cycle \(cycle) mini")

            viewModel.expand()
            // 다시 열린 뷰어도 같은 주소로 준비를 요청하지만 플레이어를 새로 만들지 않습니다.
            #if !canImport(AVKit)
                viewModel.streamPlayer.schedulePrepare(
                    url: viewModel.currentStreamURL,
                    viewModel: viewModel,
                    allowsFallback: true
                )
            #endif
            XCTAssertEqual(viewModel.currentItem?.id, "videoA", "cycle \(cycle) expand")
            XCTAssertEqual(ObjectIdentifier(viewModel.streamPlayer), engineID, "cycle \(cycle) expand")
            XCTAssertEqual(viewModel.streamPlayer.teardownCount, teardownBaseline, "cycle \(cycle) expand")
            XCTAssertEqual(viewModel.playbackToken, token, "cycle \(cycle) expand")
            XCTAssertEqual(viewModel.position, position, accuracy: 0.001, "cycle \(cycle) expand")
            XCTAssertTrue(viewModel.isPlaying, "cycle \(cycle) expand")
            #if !canImport(AVKit)
                XCTAssertEqual(viewModel.streamPlayer.playerObjectID, playerID, "cycle \(cycle) expand")
            #endif
        }

        // 다른 영상으로 넘어가면 그때만 지난 플레이어를 정리하고 새 주소를 받습니다.
        viewModel.goTo(itemID: "videoB")
        XCTAssertGreaterThan(viewModel.streamPlayer.teardownCount, teardownBaseline)
        #if !canImport(AVKit)
            await viewModel.loadCurrentContent()
            viewModel.streamPlayer.schedulePrepare(
                url: viewModel.currentStreamURL,
                viewModel: viewModel,
                allowsFallback: true
            )
            XCTAssertEqual(viewModel.currentItem?.id, "videoB")
            XCTAssertNotNil(viewModel.streamPlayer.playerObjectID)
            XCTAssertNotEqual(viewModel.streamPlayer.playerObjectID, playerID)
        #endif
    }

    func testSwipeGalleryMovesOnlyToAdjacentNeighborAndNeverWhileMini() {
        let viewModel = MediaViewModel(actions: streamingActions())
        let items = galleryItems()
        viewModel.open(item: items[1], in: items)
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")

        // 작은 화면으로 내려 둔 동안에는 가로 쓸기로 항목을 바꾸지 않습니다.
        viewModel.minimize()
        XCTAssertFalse(viewModel.swipeGallery(.next))
        XCTAssertFalse(viewModel.swipeGallery(.previous))
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        viewModel.expand()

        // 사용자가 쓴 방향의 바로 이웃 한 페이지만 옮겨 갑니다.
        XCTAssertTrue(viewModel.swipeGallery(.previous))
        XCTAssertEqual(viewModel.currentItem?.id, "photo")
        XCTAssertFalse(viewModel.swipeGallery(.previous))
        XCTAssertEqual(viewModel.currentItem?.id, "photo")
        XCTAssertTrue(viewModel.swipeGallery(.next))
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
        XCTAssertTrue(viewModel.swipeGallery(.next))
        XCTAssertEqual(viewModel.currentItem?.id, "videoB")
        XCTAssertTrue(viewModel.swipeGallery(.next))
        XCTAssertEqual(viewModel.currentItem?.id, "videoC")
        XCTAssertFalse(viewModel.swipeGallery(.next))
        XCTAssertEqual(viewModel.currentItem?.id, "videoC")
    }

    func testSwipeGallerySkipsItemsThatAreNotGalleryPages() {
        let items = [
            item(id: "videoA", name: "IMG_9730.MOV"),
            item(id: "song", name: "노래.mp3"),
            item(id: "videoB", name: "IMG_9731.MOV"),
        ]
        let viewModel = MediaViewModel(actions: streamingActions())
        viewModel.open(item: items[0], in: items)
        // 갤러리 페이지가 아닌 오디오 파일을 건너뛰고 다음 동영상으로 옮겨 갑니다.
        XCTAssertTrue(viewModel.swipeGallery(.next))
        XCTAssertEqual(viewModel.currentItem?.id, "videoB")
        XCTAssertTrue(viewModel.swipeGallery(.previous))
        XCTAssertEqual(viewModel.currentItem?.id, "videoA")
    }
}

// swiftlint:enable type_body_length

/// 항목별 스트림 주소 발급 횟수를 세는 도우미입니다.
private final class StreamURLCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func record(_: String) {
        lock.lock()
        value += 1
        lock.unlock()
    }
}
