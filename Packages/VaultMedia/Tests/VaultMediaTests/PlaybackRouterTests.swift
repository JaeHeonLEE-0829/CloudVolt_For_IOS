import Foundation
import VaultMedia
import XCTest

final class PlaybackRouterTests: XCTestCase {
    func testVLCOnlyExtensionsUseFallback() {
        for ext in ["mkv", "avi", "wmv", "flv", "webm"] {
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

    func testUnavailableEngineThrowsKoreanError() async throws {
        let engine = VLCUnavailableEngine(fileExtension: ".mkv")
        XCTAssertEqual(engine.fileExtension, "mkv")
        do {
            try await engine.play(url: XCTUnwrap(URL(string: "http://127.0.0.1:1/stream/x")))
            XCTFail("재생이 실패해야 합니다")
        } catch let error as PlaybackError {
            XCTAssertEqual(error, .engineUnavailable(fileExtension: "mkv"))
            XCTAssertEqual(error.errorDescription, "이 형식은 아직 재생할 수 없어요.")
        } catch {
            XCTFail("예상과 다른 오류: \(error)")
        }
        // 일시정지/정지/탐색은 자리표시 엔진에서 아무 일도 하지 않습니다.
        engine.pause()
        engine.stop()
        engine.seek(to: 0.5)
    }
}
