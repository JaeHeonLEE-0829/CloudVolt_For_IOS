import Foundation
import VaultCore
import VaultUI
import XCTest

/// 사진 앱 저장 결과가 화면에 거짓으로 전달되지 않는지 확인합니다.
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
        let viewModel = MediaViewModel(actions: MediaActions(saveToPhotos: { _ in }))
        let item = photo
        viewModel.open(item: item, in: [item])

        let saved = await viewModel.saveToPhotos()

        XCTAssertTrue(saved)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isSavingToPhotos)
    }

    func testSaveToPhotosFailureShowsAdapterMessage() async {
        let actions = MediaActions(
            saveToPhotos: { _ in throw MediaActionUserError(message: "저장 실패 안내") }
        )
        let viewModel = MediaViewModel(actions: actions)
        let item = photo
        viewModel.open(item: item, in: [item])

        let saved = await viewModel.saveToPhotos()

        XCTAssertFalse(saved)
        XCTAssertEqual(viewModel.errorMessage, "저장 실패 안내")
        XCTAssertFalse(viewModel.isSavingToPhotos)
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
        let viewModel = MediaViewModel(actions: MediaActions(saveToPhotos: { _ in }))

        let saved = await viewModel.saveToPhotos()

        XCTAssertFalse(saved)
    }
}
