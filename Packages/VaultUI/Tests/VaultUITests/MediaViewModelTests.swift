import Foundation
import VaultCore
import VaultUI
import XCTest

@MainActor
final class MediaViewModelTests: XCTestCase {
    private func item(
        id: String,
        name: String,
        isDirectory: Bool = false
    ) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: isDirectory,
            size: 1_000,
            path: "/\(name)"
        )
    }

    private var siblings: [VaultBrowserItem] {
        [
            item(id: "folder", name: "사진", isDirectory: true),
            item(id: "photo-1", name: "여행 사진.jpg"),
            item(id: "archive", name: "백업.zip"),
            item(id: "photo-2", name: "바다 사진.jpg"),
            item(id: "video", name: "기록 영상.mp4"),
            item(id: "audio", name: "녹음 파일.m4a"),
            item(id: "pdf", name: "보고서.pdf"),
            item(id: "text", name: "메모.txt"),
            item(id: "unknown", name: "알수없음.xyz"),
        ]
    }

    // MARK: - 종류 필터와 열기

    func testOpenFiltersToViewableMediaOnly() {
        let viewModel = MediaViewModel()
        let items = siblings
        viewModel.open(item: items[1], in: items)

        XCTAssertEqual(
            viewModel.items.map(\.id),
            ["photo-1", "photo-2", "video", "audio", "pdf", "text"]
        )
        XCTAssertEqual(viewModel.currentItem?.id, "photo-1")
        XCTAssertFalse(viewModel.canGoPrevious)
        XCTAssertTrue(viewModel.canGoNext)
    }

    func testOpenUnviewableItemShowsOnlyThatItemForQuickLook() {
        let viewModel = MediaViewModel()
        let items = siblings
        let unknown = items[8]
        viewModel.open(item: unknown, in: items)

        XCTAssertEqual(viewModel.items.map(\.id), ["unknown"])
        XCTAssertEqual(viewModel.currentItem?.id, "unknown")
        XCTAssertFalse(viewModel.canGoNext)
        XCTAssertFalse(viewModel.canGoPrevious)
    }

    func testIsViewableAndIsPDF() {
        XCTAssertTrue(MediaViewModel.isViewable(item(id: "a", name: "사진.png")))
        XCTAssertTrue(MediaViewModel.isViewable(item(id: "b", name: "문서.docx")))
        XCTAssertFalse(MediaViewModel.isViewable(item(id: "c", name: "압축.zip")))
        XCTAssertFalse(MediaViewModel.isViewable(item(id: "d", name: "폴더", isDirectory: true)))
        XCTAssertTrue(MediaViewModel.isPDF(item(id: "e", name: "보고서.PDF")))
        XCTAssertFalse(MediaViewModel.isPDF(item(id: "f", name: "문서.docx")))
    }

    // MARK: - 다음 / 이전 / 바로 이동

    func testNextPreviousAndBounds() {
        let viewModel = MediaViewModel()
        let items = siblings
        viewModel.open(item: items[1], in: items)

        viewModel.previous()
        XCTAssertEqual(viewModel.currentItem?.id, "photo-1")

        viewModel.next()
        XCTAssertEqual(viewModel.currentItem?.id, "photo-2")
        XCTAssertTrue(viewModel.canGoPrevious)

        viewModel.goTo(itemID: "text")
        XCTAssertEqual(viewModel.currentItem?.id, "text")
        XCTAssertFalse(viewModel.canGoNext)

        viewModel.next()
        XCTAssertEqual(viewModel.currentItem?.id, "text")

        viewModel.goTo(itemID: "없는-항목")
        XCTAssertEqual(viewModel.currentItem?.id, "text")
    }

    func testCloseResetsState() {
        let viewModel = MediaViewModel()
        let items = siblings
        viewModel.open(item: items[4], in: items)
        viewModel.duration = 600
        viewModel.togglePlay()
        viewModel.close()

        XCTAssertTrue(viewModel.items.isEmpty)
        XCTAssertNil(viewModel.currentItem)
        XCTAssertFalse(viewModel.isPlaying)
        XCTAssertEqual(viewModel.position, 0)
        XCTAssertEqual(viewModel.duration, 0)
    }

    // MARK: - 재생 제어

    func testTogglePlaySeekAndTick() {
        let viewModel = MediaViewModel()
        let items = siblings
        viewModel.open(item: items[4], in: items)
        viewModel.duration = 100

        XCTAssertFalse(viewModel.isPlaying)
        viewModel.togglePlay()
        XCTAssertTrue(viewModel.isPlaying)

        viewModel.tick(elapsed: 10)
        XCTAssertEqual(viewModel.position, 10, accuracy: 0.001)

        viewModel.seek(to: 250)
        XCTAssertEqual(viewModel.position, 100, accuracy: 0.001)
        viewModel.seek(to: -5)
        XCTAssertEqual(viewModel.position, 0, accuracy: 0.001)

        viewModel.seek(to: 95)
        viewModel.tick(elapsed: 10)
        XCTAssertEqual(viewModel.position, 100, accuracy: 0.001)
        XCTAssertFalse(viewModel.isPlaying)

        // 끝에서 다시 재생하면 처음부터 시작합니다.
        viewModel.togglePlay()
        XCTAssertTrue(viewModel.isPlaying)
        XCTAssertEqual(viewModel.position, 0, accuracy: 0.001)
    }

    func testTogglePlayDoesNothingForPhoto() {
        let viewModel = MediaViewModel()
        let items = siblings
        viewModel.open(item: items[1], in: items)
        viewModel.togglePlay()
        XCTAssertFalse(viewModel.isPlaying)
    }

    func testSetRateAndTrackSelection() {
        let viewModel = MediaViewModel()
        viewModel.setRate(1.5)
        XCTAssertEqual(viewModel.preferences.rate, 1.5, accuracy: 0.001)

        viewModel.selectSubtitle(trackID: "ko")
        XCTAssertEqual(viewModel.preferences.subtitleTrackID, "ko")
        viewModel.selectSubtitle(trackID: nil)
        XCTAssertNil(viewModel.preferences.subtitleTrackID)

        viewModel.selectAudio(trackID: "en")
        XCTAssertEqual(viewModel.preferences.audioTrackID, "en")
        viewModel.selectAudio(trackID: nil)
        XCTAssertNil(viewModel.preferences.audioTrackID)
    }

    // MARK: - 이어보기

    func testResumeSavedAndRestoredWhenDurationKnown() {
        let items = siblings
        let first = MediaViewModel()
        first.open(item: items[4], in: items)
        first.duration = 600
        first.seek(to: 120)
        first.saveResume()
        first.close()

        let second = MediaViewModel(resumeStore: first.resumeStore)
        second.open(item: items[4], in: items)
        // 길이를 알기 전에는 위치가 0이고, 길이가 정해지면 이어봅니다.
        XCTAssertEqual(second.position, 0, accuracy: 0.001)
        second.duration = 600
        XCTAssertEqual(second.position, 120, accuracy: 0.001)
    }

    func testResumeNotSavedWithoutDuration() {
        let items = siblings
        let viewModel = MediaViewModel()
        viewModel.open(item: items[4], in: items)
        viewModel.seek(to: 120)
        viewModel.saveResume()
        XCTAssertNil(
            viewModel.resumeStore.resumePosition(itemID: "video", duration: 600)
        )
    }

    func testMovingToNextSavesResumeOfPrevious() {
        let items = siblings
        let viewModel = MediaViewModel()
        viewModel.open(item: items[4], in: items)
        viewModel.duration = 600
        viewModel.seek(to: 200)
        viewModel.next()

        XCTAssertEqual(viewModel.currentItem?.id, "audio")
        XCTAssertEqual(
            viewModel.resumeStore.resumePosition(itemID: "video", duration: 600),
            200
        )
    }

    // MARK: - 내용 불러오기

    func testLoadTextAndPDFContent() async {
        let actions = MediaActions(
            loadText: { _ in "안녕하세요" },
            loadPDFData: { _ in Data([0x25, 0x50, 0x44, 0x46]) }
        )
        let viewModel = MediaViewModel(actions: actions)
        let items = siblings

        viewModel.open(item: items[7], in: items)
        await viewModel.loadCurrentContent()
        XCTAssertEqual(viewModel.textContent, "안녕하세요")
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNil(viewModel.errorMessage)

        viewModel.goTo(itemID: "pdf")
        await viewModel.loadCurrentContent()
        XCTAssertEqual(viewModel.pdfData?.count, 4)
    }

    func testPreloadNeighborsFetchesOnlyPhotosAndVideosBesideAPhoto() async {
        let (requested, continuation) = AsyncStream.makeStream(of: String.self)
        let viewModel = MediaViewModel(actions: MediaActions(thumbnailData: { item, _ in
            continuation.yield(item.id)
            return nil
        }))
        let items = siblings
        viewModel.open(item: items[3], in: items)
        await viewModel.preloadNeighbors()
        // 동영상을 볼 때는 지금 재생을 늦추지 않도록 아무것도 받지 않습니다.
        viewModel.goTo(itemID: "video")
        await viewModel.preloadNeighbors()
        continuation.finish()

        var ids: [String] = []
        for await id in requested {
            ids.append(id)
        }
        XCTAssertEqual(ids.sorted(), ["photo-1", "video"])
    }

    func testLoadFailureShowsKoreanError() async {
        struct LoadError: Error {}
        let actions = MediaActions(
            loadText: { _ in throw LoadError() }
        )
        let viewModel = MediaViewModel(actions: actions)
        let items = siblings
        viewModel.open(item: items[7], in: items)
        await viewModel.loadCurrentContent()

        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isLoading)
        viewModel.dismissError()
        XCTAssertNil(viewModel.errorMessage)
    }

    func testMockActionsReturnEmptyContent() async {
        let viewModel = MediaViewModel()
        let items = siblings

        viewModel.open(item: items[7], in: items)
        await viewModel.loadCurrentContent()
        XCTAssertEqual(viewModel.textContent, "")

        viewModel.goTo(itemID: "photo-1")
        await viewModel.loadCurrentContent()
        XCTAssertNil(viewModel.currentThumbnailData)

        viewModel.goTo(itemID: "video")
        await viewModel.loadCurrentContent()
        XCTAssertNil(viewModel.currentStreamURL)
    }

    // MARK: - 표시 도우미

    func testTimeTextFormatting() {
        XCTAssertEqual(MediaViewModel.timeText(0), "0:00")
        XCTAssertEqual(MediaViewModel.timeText(65), "1:05")
        XCTAssertEqual(MediaViewModel.timeText(3_723), "1:02:03")
        XCTAssertEqual(MediaViewModel.timeText(-10), "0:00")
    }
}
