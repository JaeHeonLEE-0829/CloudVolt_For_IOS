import AVFoundation
import VaultCore
@testable import VaultUI
import XCTest

final class MusicPlayerTests: XCTestCase {
    /// 셔플을 켜고 꺼도 앱이 종료되지 않아야 합니다(1.0.0에서 누르는 즉시 종료).
    @MainActor
    func testToggleShuffleDoesNotCrash() {
        let song = VaultBrowserItem(id: "a", name: "a.mp3", isDirectory: false, size: 1, path: "/a.mp3")
        let player = MusicPlayer(actions: MediaActions())
        player.play(song, in: [song])
        player.toggleShuffle()
        XCTAssertEqual(player.queue?.isShuffled, true)
        player.toggleShuffle()
        XCTAssertEqual(player.queue?.isShuffled, false)
        player.stop()
    }

    /// 불러오기가 끝나지 않으면 오류로 바뀌어 다시 시도할 수 있어야 합니다.
    @MainActor
    func testStuckLoadingBecomesRetryableError() async throws {
        let song = VaultBrowserItem(id: "a", name: "a.mp3", isDirectory: false, size: 1, path: "/a.mp3")
        let player = MusicPlayer(actions: MediaActions(streamURL: { _ in
            try await Task.sleep(for: .seconds(60))
            return nil
        }))
        player.loadTimeout = .milliseconds(50)
        player.play(song, in: [song])
        XCTAssertTrue(player.isLoading)
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(player.isLoading)
        XCTAssertNotNil(player.errorMessage)
        player.stop()
    }

    /// 불러오는 중에 멈춘 곡은 통화가 끝나도 저절로 재생하지 않습니다.
    @MainActor
    func testPauseWhileLoadingIsKept() async throws {
        let song = VaultBrowserItem(id: "a", name: "a.mp3", isDirectory: false, size: 1, path: "/a.mp3")
        let player = MusicPlayer(actions: MediaActions(streamURL: { _ in
            try await Task.sleep(for: .seconds(60))
            return nil
        }))
        player.play(song, in: [song])
        XCTAssertTrue(player.wantsPlayback)
        player.pause()
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue]
        )
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(player.isLoading)
        XCTAssertFalse(player.wantsPlayback)
        player.resume()
        XCTAssertTrue(player.wantsPlayback)
        player.stop()
        XCTAssertFalse(player.wantsPlayback)
    }

    func testRepairsKoreanTagsReadAsLatin1() {
        // "가나"의 CP949 바이트(B0 A1 B3 AA)를 Latin-1로 읽은 글자입니다.
        XCTAssertEqual(MusicPlayer.repairedKorean("\u{B0}\u{A1}\u{B3}\u{AA}"), "가나")
    }

    func testKeepsCorrectTags() {
        for text in ["Hello", "가나다", "Caf\u{E9}", "Bj\u{F6}rk"] {
            XCTAssertEqual(MusicPlayer.repairedKorean(text), text)
        }
    }
}
