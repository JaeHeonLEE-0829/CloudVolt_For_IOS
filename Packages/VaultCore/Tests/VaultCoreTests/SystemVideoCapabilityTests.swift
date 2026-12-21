import Foundation
import VaultCore
import XCTest

final class SystemVideoCapabilityTests: XCTestCase {
    private func track(
        playable: Bool = true,
        decodable: Bool = true,
        width: Double = 1_920,
        height: Double = 1_080
    ) -> SystemVideoTrackInfo {
        SystemVideoTrackInfo(isPlayable: playable, isDecodable: decodable, width: width, height: height)
    }

    func testPlayableDecodableTrackRendersVideo() {
        let capability = SystemVideoCapability(assetIsPlayable: true, videoTracks: [track()])
        XCTAssertTrue(capability.canRenderVideo)
    }

    func testUnsupportedCodecTrackCannotRenderVideo() {
        // VP9·AV1·`hev1` HEVC·MPEG-4 Part 2 처럼 시스템 디코더에 없는 트랙입니다.
        let capability = SystemVideoCapability(
            assetIsPlayable: false,
            videoTracks: [track(playable: false, decodable: false)]
        )
        XCTAssertFalse(capability.canRenderVideo)
    }

    func testTrackMustBePlayableDecodableAndSized() {
        XCTAssertFalse(
            SystemVideoCapability(assetIsPlayable: true, videoTracks: [track(playable: false)]).canRenderVideo
        )
        XCTAssertFalse(
            SystemVideoCapability(assetIsPlayable: true, videoTracks: [track(decodable: false)]).canRenderVideo
        )
        XCTAssertFalse(
            SystemVideoCapability(assetIsPlayable: true, videoTracks: [track(width: 0)]).canRenderVideo
        )
        XCTAssertFalse(
            SystemVideoCapability(assetIsPlayable: true, videoTracks: [track(height: 0)]).canRenderVideo
        )
    }

    func testAudioOnlyFileCannotRenderVideo() {
        XCTAssertFalse(
            SystemVideoCapability(assetIsPlayable: true, videoTracks: []).canRenderVideo
        )
    }

    func testAssetMustBePlayable() {
        XCTAssertFalse(
            SystemVideoCapability(assetIsPlayable: false, videoTracks: [track()]).canRenderVideo
        )
    }

    func testOneRenderableTrackIsEnough() {
        let capability = SystemVideoCapability(
            assetIsPlayable: true,
            videoTracks: [track(playable: false), track()]
        )
        XCTAssertTrue(capability.canRenderVideo)
    }
}
