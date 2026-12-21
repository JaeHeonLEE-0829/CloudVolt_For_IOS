import Foundation
import VaultCore
import VaultUI
import XCTest

/// 스트리밍 요청이 어느 항목으로 나갔는지 기록합니다.
private actor StreamRecorder {
    private var requestedIDs: [String] = []
    private let failingIDs: Set<String>

    init(failingIDs: Set<String> = []) {
        self.failingIDs = failingIDs
    }

    struct Failure: Error {}

    func url(for item: VaultBrowserItem) throws -> URL {
        requestedIDs.append(item.id)
        if failingIDs.contains(item.id) {
            throw Failure()
        }
        return URL(string: "http://127.0.0.1:1/\(item.id).mp4")!
    }

    func recordedIDs() -> [String] {
        requestedIDs
    }
}

@MainActor
final class MediaViewModelQualityTests: XCTestCase {
    private let sourceDate = Date(timeIntervalSince1970: 5_000)

    private var source: VaultBrowserItem {
        VaultBrowserItem(
            id: "video",
            name: "기록 영상.mp4",
            isDirectory: false,
            size: 1_000,
            modifiedAt: sourceDate,
            path: "/영상/기록 영상.mp4"
        )
    }

    private func companion(
        id: String,
        quality: LiteCopyName.Quality,
        of source: VaultBrowserItem,
        modifiedAt: Date
    ) -> VaultBrowserItem {
        let name = LiteCopyName.companionName(
            sourceName: source.name,
            quality: quality,
            sourceSize: source.size
        )
        return VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: false,
            size: 300,
            modifiedAt: modifiedAt,
            path: "/영상/\(name)"
        )
    }

    private func viewModel(
        recorder: StreamRecorder,
        companions: @escaping @Sendable (VaultBrowserItem) async -> [VaultBrowserItem]
    ) -> MediaViewModel {
        let actions = MediaActions(
            streamURL: { item in try await recorder.url(for: item) },
            liteCopyItems: companions
        )
        return MediaViewModel(actions: actions)
    }

    func testDefaultPlaysHighestValidCompanionAndSetQualityKeepsPosition() async {
        let video = source
        let copy720 = companion(id: "copy720", quality: .p720, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let copy480 = companion(id: "copy480", quality: .p480, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let recorder = StreamRecorder()
        let viewModel = viewModel(recorder: recorder) { _ in [video, copy480, copy720] }
        viewModel.open(item: video, in: [video])

        await viewModel.loadCurrentContent()

        // 유효한 사본이 있으면 720p를 기본으로 골라 바로 재생합니다.
        XCTAssertEqual(viewModel.quality, .p720)
        XCTAssertEqual(viewModel.availableQualities, [.original, .p720, .p480])
        XCTAssertTrue(viewModel.hasLiteCopies)
        XCTAssertEqual(viewModel.currentPlaybackItem?.id, "copy720")
        XCTAssertNotNil(viewModel.currentStreamURL)
        let initialRequests = await recorder.recordedIDs()
        XCTAssertEqual(initialRequests, ["copy720"])

        viewModel.duration = 600
        viewModel.togglePlay()
        viewModel.seek(to: 120)
        viewModel.setRate(1.5)
        viewModel.selectSubtitle(trackID: "ko")

        await viewModel.setQuality(.p480)
        let afterSwitch = await recorder.recordedIDs()
        XCTAssertEqual(afterSwitch, ["copy720", "copy480"])
        XCTAssertEqual(viewModel.quality, .p480)
        XCTAssertEqual(viewModel.currentPlaybackItem?.id, "copy480")
        XCTAssertEqual(viewModel.position, 120, accuracy: 0.001)
        XCTAssertEqual(viewModel.preferences.rate, 1.5)
        XCTAssertEqual(viewModel.preferences.subtitleTrackID, "ko")
        XCTAssertTrue(viewModel.isPlaying)

        await viewModel.setQuality(.original)
        let finalRequests = await recorder.recordedIDs()
        XCTAssertEqual(finalRequests, ["copy720", "copy480", "video"])
        XCTAssertEqual(viewModel.quality, .original)
        XCTAssertEqual(viewModel.currentPlaybackItem?.id, "video")
        XCTAssertEqual(viewModel.position, 120, accuracy: 0.001)
    }

    func testOnly480CopyIsDefaultWhen720IsMissing() async {
        let video = source
        let copy480 = companion(id: "copy480", quality: .p480, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let recorder = StreamRecorder()
        let viewModel = viewModel(recorder: recorder) { _ in [video, copy480] }
        viewModel.open(item: video, in: [video])

        await viewModel.loadCurrentContent()

        XCTAssertEqual(viewModel.quality, .p480)
        XCTAssertEqual(viewModel.availableQualities, [.original, .p480])
        // 고를 수 없는 화질은 바꾸지 않습니다.
        await viewModel.setQuality(.p720)
        XCTAssertEqual(viewModel.quality, .p480)
    }

    func testNoValidCopyKeepsOriginalAndHidesQuality() async {
        let video = source
        let staleCopy = companion(id: "stale", quality: .p480, of: video, modifiedAt: sourceDate)
        let changedVideo = VaultBrowserItem(
            id: video.id,
            name: video.name,
            isDirectory: false,
            size: video.size,
            modifiedAt: sourceDate.addingTimeInterval(10 * 60),
            path: video.path
        )
        let recorder = StreamRecorder()
        let viewModel = viewModel(recorder: recorder) { _ in [changedVideo, staleCopy] }
        viewModel.open(item: changedVideo, in: [changedVideo])

        await viewModel.loadCurrentContent()

        XCTAssertEqual(viewModel.quality, .original)
        XCTAssertEqual(viewModel.availableQualities, [.original])
        XCTAssertFalse(viewModel.hasLiteCopies)
        let requested = await recorder.recordedIDs()
        XCTAssertEqual(requested, ["video"])
    }

    func testFailedQualitySwitchRestoresPreviousQuality() async {
        let video = source
        let copy720 = companion(id: "copy720", quality: .p720, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let copy480 = companion(id: "copy480", quality: .p480, of: video, modifiedAt: sourceDate.addingTimeInterval(10))
        let recorder = StreamRecorder(failingIDs: ["copy480"])
        let viewModel = viewModel(recorder: recorder) { _ in [video, copy720, copy480] }
        viewModel.open(item: video, in: [video])

        await viewModel.loadCurrentContent()
        XCTAssertEqual(viewModel.quality, .p720)

        await viewModel.setQuality(.p480)
        XCTAssertEqual(viewModel.quality, .p720)
        XCTAssertEqual(viewModel.currentPlaybackItem?.id, "copy720")
        XCTAssertNotNil(viewModel.errorMessage)
    }
}
