import Foundation
import VaultCore
import VaultUI
import XCTest

/// 사진 앱 저장 결과·진행률·취소가 화면에 거짓으로 전달되지 않는지 확인합니다.
@MainActor
final class MediaViewModelSaveTests: XCTestCase {
    private var photo: VaultBrowserItem {
        VaultBrowserItem(
            id: "photo-1",
            name: "여행 사진.jpg",
            isDirectory: false,
            size: 1_000,
            path: "/여행 사진.jpg"
        )
    }

    func testSaveToPhotosReportsSuccessOnlyWhenSaved() async {
        let viewModel = MediaViewModel(actions: MediaActions(saveToPhotos: { _, _ in }))
        let item = photo
        viewModel.open(item: item, in: [item])

        let saved = await viewModel.saveToPhotos()

        XCTAssertTrue(saved)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isSavingToPhotos)
        XCTAssertEqual(viewModel.saveProgress, 0, accuracy: 0.0001)
    }

    func testSaveToPhotosFailureShowsAdapterMessage() async {
        let actions = MediaActions(
            saveToPhotos: { _, _ in throw MediaActionUserError(message: "저장 실패 안내") }
        )
        let viewModel = MediaViewModel(actions: actions)
        let item = photo
        viewModel.open(item: item, in: [item])

        let saved = await viewModel.saveToPhotos()

        XCTAssertFalse(saved)
        XCTAssertEqual(viewModel.errorMessage, "저장 실패 안내")
        XCTAssertFalse(viewModel.isSavingToPhotos)
    }

    func testStartSaveToPhotosReportsProgressAndSavedOutcome() async {
        let actions = MediaActions(saveToPhotos: { _, onProgress in
            await onProgress(0.4)
            try await Task.sleep(for: .milliseconds(200))
        })
        let viewModel = MediaViewModel(actions: actions)
        let item = photo
        viewModel.open(item: item, in: [item])

        viewModel.startSaveToPhotos()

        await waitUntil { viewModel.saveProgress == 0.4 }
        XCTAssertTrue(viewModel.isSavingToPhotos)
        await waitUntil { viewModel.saveOutcome != nil }
        XCTAssertEqual(viewModel.saveOutcome, .saved)
        XCTAssertFalse(viewModel.isSavingToPhotos)
        XCTAssertEqual(viewModel.saveProgress, 0, accuracy: 0.0001)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testCancelSaveToPhotosStopsWorkAndReportsCancelled() async {
        let actions = MediaActions(saveToPhotos: { _, _ in
            try await Task.sleep(for: .seconds(5))
        })
        let viewModel = MediaViewModel(actions: actions)
        let item = photo
        viewModel.open(item: item, in: [item])

        viewModel.startSaveToPhotos()
        await waitUntil { viewModel.isSavingToPhotos }
        viewModel.cancelSaveToPhotos()

        await waitUntil { viewModel.saveOutcome != nil }
        XCTAssertEqual(viewModel.saveOutcome, .cancelled)
        XCTAssertFalse(viewModel.isSavingToPhotos)
        XCTAssertEqual(viewModel.saveProgress, 0, accuracy: 0.0001)
        // 취소는 오류처럼 보이지 않아야 합니다.
        XCTAssertNil(viewModel.errorMessage)
    }

    func testAdapterCancellationIsReportedAsCancelledWithoutError() async {
        let actions = MediaActions(saveToPhotos: { _, _ in
            throw CancellationError()
        })
        let viewModel = MediaViewModel(actions: actions)
        let item = photo
        viewModel.open(item: item, in: [item])

        viewModel.startSaveToPhotos()

        await waitUntil { viewModel.saveOutcome != nil }
        XCTAssertEqual(viewModel.saveOutcome, .cancelled)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testPrepareShareFileDeletesFileWhenViewerClosedMeanwhile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var actions = MediaActions.mock
        actions.exportFile = { _, _ in
            try await Task.sleep(for: .milliseconds(200))
            return url
        }
        let viewModel = MediaViewModel(actions: actions)
        let item = photo

        viewModel.open(item: item, in: [item])
        let shared = await viewModel.prepareShareFile()
        XCTAssertEqual(shared, url)

        async let closedMeanwhile = viewModel.prepareShareFile()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(viewModel.isPreparingShare)
        viewModel.close()
        let result = await closedMeanwhile
        XCTAssertNil(result)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(viewModel.isPreparingShare)
    }

    func testSaveToPhotosWithoutItemSavesNothing() async {
        let viewModel = MediaViewModel(actions: MediaActions(saveToPhotos: { _, _ in }))

        let saved = await viewModel.saveToPhotos()

        XCTAssertFalse(saved)
    }

    /// 비동기 작업이 끝날 때까지 짧게 기다립니다.
    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("조건이 제한 시간 안에 충족되지 않았습니다.")
    }
}
