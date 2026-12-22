import Foundation
import VaultMedia
import XCTest

final class PlaybackRouterTests: XCTestCase {
    func testVLCOnlyExtensionsUseFallback() {
        for ext in ["mkv", "avi", "wmv", "flv", "webm", "divx", "mpg", "rmvb", "ogg", "opus", "wma"] {
            XCTAssertEqual(
                MediaPlaybackRouter.preferredEngineKind(fileExtension: ext),
                .vlcFallback,
                "\(ext)은 VLCKit 폴백이어야 합니다"
            )
        }
    }

    func testAVFoundationExtensions() {
        for ext in ["mp4", "mov", "m4v", "mp3", "m4a", "aac", "wav", ""] {
            XCTAssertEqual(
                MediaPlaybackRouter.preferredEngineKind(fileExtension: ext),
                .avFoundation,
                "\(ext)은 AVFoundation이어야 합니다"
            )
        }
    }

    func testRouterNormalizesCaseAndDot() {
        XCTAssertEqual(
            MediaPlaybackRouter.preferredEngineKind(fileExtension: ".MKV"),
            .vlcFallback
        )
        XCTAssertEqual(
            MediaPlaybackRouter.preferredEngineKind(fileExtension: "Mp4"),
            .avFoundation
        )
    }
}

final class FallbackPlaybackTrackerTests: XCTestCase {
    private func active(_ time: TimeInterval, of duration: TimeInterval = 100) -> FallbackPlaybackSample {
        FallbackPlaybackSample(phase: .active, time: time, duration: duration)
    }

    func testStartsOnceThenAdvances() {
        var tracker = FallbackPlaybackTracker()
        XCTAssertEqual(tracker.event(for: active(0), now: 0), .none)
        XCTAssertEqual(tracker.event(for: active(0.4), now: 1), .started)
        XCTAssertEqual(tracker.event(for: active(0.9), now: 1.5), .advanced(to: 0.9))
    }

    func testUnknownDurationStartsAfterGrace() {
        var tracker = FallbackPlaybackTracker()
        XCTAssertEqual(tracker.event(for: active(0.5, of: 0), now: 0), .none)
        XCTAssertEqual(tracker.event(for: active(2.1, of: 0), now: 2), .started)
    }

    func testIgnoresStaleTimeRightAfterSeek() {
        var tracker = FallbackPlaybackTracker()
        _ = tracker.event(for: active(1), now: 0)
        tracker.noteSeek(to: 60, now: 10)
        XCTAssertEqual(tracker.event(for: active(1.5), now: 10.5), .none)
        XCTAssertEqual(tracker.event(for: active(60), now: 11), .advanced(to: 60))
    }

    func testBufferingUntilFirstFrameAndWhileTimeStandsStill() {
        var tracker = FallbackPlaybackTracker()
        func isBuffering(at time: TimeInterval, isPlaying: Bool = true, now: TimeInterval) -> Bool {
            _ = tracker.event(for: active(time), now: now)
            return tracker.isBuffering(time: time, isPlaying: isPlaying, now: now)
        }
        XCTAssertTrue(isBuffering(at: 0, now: 0))
        XCTAssertFalse(isBuffering(at: 0.4, now: 0.5))
        // 한 번 같은 값은 넘기고, 계속 멈춰 있으면 버퍼링입니다.
        XCTAssertFalse(isBuffering(at: 0.4, now: 1))
        XCTAssertTrue(isBuffering(at: 0.4, now: 1.5))
        XCTAssertFalse(isBuffering(at: 0.8, now: 2))
        // 사용자가 멈춘 것은 버퍼링이 아닙니다.
        XCTAssertFalse(isBuffering(at: 0.8, isPlaying: false, now: 5))
        XCTAssertFalse(isBuffering(at: 0.8, now: 5.5))
    }

    func testShortClipEndingBeforeStartIsNotFailure() {
        var tracker = FallbackPlaybackTracker()
        XCTAssertEqual(tracker.event(for: active(0.8, of: 0), now: 0), .none)
        XCTAssertEqual(
            tracker.event(for: FallbackPlaybackSample(phase: .ended, time: 0, duration: 0), now: 1),
            .ended
        )
    }

    /// 끊긴 스트림의 "끝남"을 믿으면 다음 동영상으로 넘어가고 보던 위치를 잃습니다.
    func testEndFarFromDurationIsFailure() {
        let ended = FallbackPlaybackSample(phase: .ended, time: 0, duration: 0)
        func tracker(at time: TimeInterval, of duration: TimeInterval) -> FallbackPlaybackTracker {
            var tracker = FallbackPlaybackTracker()
            _ = tracker.event(for: active(0.5, of: duration), now: 0)
            _ = tracker.event(for: active(time, of: duration), now: 1)
            return tracker
        }
        var cut = tracker(at: 70, of: 120)
        XCTAssertEqual(cut.event(for: ended, now: 2), .failed)
        var watched = tracker(at: 119, of: 120)
        XCTAssertEqual(watched.event(for: ended, now: 2), .ended)
        // 길이가 어림값인 긴 파일입니다.
        var estimated = tracker(at: 6_900, of: 7_200)
        XCTAssertEqual(estimated.event(for: ended, now: 2), .ended)
        // 끝 근처로 옮기자마자 끝나면 옛 위치가 아니라 옮긴 위치로 판단합니다.
        var jumped = tracker(at: 5, of: 120)
        jumped.noteSeek(to: 118, now: 2)
        XCTAssertEqual(jumped.event(for: active(5, of: 120), now: 2.5), .none)
        XCTAssertEqual(jumped.event(for: ended, now: 3), .ended)
    }

    func testEndWithoutAnyFrameIsFailure() {
        let ended = FallbackPlaybackSample(phase: .ended, time: 0, duration: 0)
        var neverPlayed = FallbackPlaybackTracker()
        XCTAssertEqual(neverPlayed.event(for: ended, now: 0), .failed)

        var played = FallbackPlaybackTracker()
        _ = played.event(for: active(1, of: 2), now: 0)
        XCTAssertEqual(played.event(for: ended, now: 1), .ended)
        XCTAssertEqual(
            played.event(for: FallbackPlaybackSample(phase: .failed, time: 1, duration: 100), now: 2),
            .failed
        )
    }
}
