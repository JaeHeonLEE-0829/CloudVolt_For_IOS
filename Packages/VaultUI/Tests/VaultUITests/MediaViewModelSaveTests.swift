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

    func testSaveToPhotosWithoutItemSavesNothing() async {
        let viewModel = MediaViewModel(actions: MediaActions(saveToPhotos: { _ in }))

        let saved = await viewModel.saveToPhotos()

        XCTAssertFalse(saved)
    }
}
