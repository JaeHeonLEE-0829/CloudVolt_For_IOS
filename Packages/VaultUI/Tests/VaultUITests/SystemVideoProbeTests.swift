import Foundation
@testable import VaultUI
import XCTest

/// 실제 코덱별 mp4 파일로 AVFoundation의 영상 표시 가능 판정을 확인합니다.
///
/// 저장소 크기를 줄이려고 32~64px, 0.4~0.6초짜리 작은 파일을 씁니다.
/// 확장자는 모두 `.mp4`지만 영상 코덱이 달라 결과가 갈립니다.
@MainActor
final class SystemVideoProbeTests: XCTestCase {
    private func fixtureURL(_ name: String) throws -> URL {
        let url = Bundle.module.url(
            forResource: name,
            withExtension: "mp4",
            subdirectory: "Fixtures"
        )
        return try XCTUnwrap(url, "\(name).mp4 테스트 파일을 찾지 못했습니다")
    }

    func testH264MP4CanRenderVideo() async throws {
        let url = try fixtureURL("h264")
        let capability = await SystemVideoProbe.capability(of: url)
        let probed = try XCTUnwrap(capability)
        XCTAssertTrue(probed.canRenderVideo)
        XCTAssertEqual(probed.videoTracks.first?.width, 64)
        XCTAssertEqual(probed.videoTracks.first?.height, 64)
    }

    func testUnsupportedVideoCodecsCannotRenderVideo() async throws {
        // VP9와 `hev1`로 표시된 HEVC는 AVFoundation이 소리만 재생하고
        // 화면에는 오디오 아이콘을 보여 줍니다. 모두 대체 재생기로 넘어가야 합니다.
        // (MPEG-4 Part 2는 시뮬레이터의 AVFoundation이 재생 가능으로 답해 넣지 않습니다.
        //  코덱 지원은 기기·OS의 AVFoundation 답을 따릅니다.)
        for name in ["vp9", "hev1"] {
            let url = try fixtureURL(name)
            let capability = await SystemVideoProbe.capability(of: url)
            let probed = try XCTUnwrap(capability, name)
            XCTAssertFalse(
                probed.canRenderVideo,
                "\(name).mp4는 AVFoundation이 영상을 그리지 못해야 합니다"
            )
        }
    }

    func testMissingFileDefersJudgment() async {
        let url = URL(fileURLWithPath: "/tmp/cloudvault-missing-\(UUID().uuidString).mp4")
        let capability = await SystemVideoProbe.capability(of: url)
        // 읽지 못한 파일은 내용 판단이 아니므로 기존처럼 시스템 플레이어로 엽니다.
        XCTAssertNil(capability)
    }
}
