import Foundation
import VaultCore
import VaultUI
import XCTest

@MainActor
final class IntegrityVerifyViewModelTests: XCTestCase {
    private let folder = VaultBrowserItem(id: "folder-id", name: "사진", isDirectory: true, path: "/사진")
    private let files = (1 ... 3).map {
        IntegrityVerifyFile(id: "drive-id-\($0)", path: "/사진/\($0).jpg", cipherBytes: 100)
    }

    private func viewModel(
        run: @escaping @Sendable (IntegrityVerifyLevel) async throws -> [IntegrityVerifyResult]
    ) -> IntegrityVerifyViewModel {
        IntegrityVerifyViewModel(
            actions: IntegrityVerifyActions(
                list: { [files] _, found in
                    await found(files.count)
                    return IntegrityVerifyListing(files: files, unreadableNameCount: 2)
                },
                run: { level, _, progress in
                    await progress(1, 100)
                    return try await run(level)
                }
            )
        )
    }

    private func result(_ index: Int, _ status: IntegrityVerifyStatus) -> IntegrityVerifyResult {
        IntegrityVerifyResult(id: files[index].id, path: files[index].path, status: status, detail: "설명")
    }

    func testNeedsTargetAndConfirmationBeforeDownloading() async {
        let results = [result(0, .ok), result(1, .damaged), result(2, .unchecked)]
        let viewModel = viewModel { _ in results }
        viewModel.level = .full
        viewModel.start()
        XCTAssertEqual(viewModel.state, .idle)

        viewModel.select(folder)
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.state, .confirming)
        XCTAssertEqual(viewModel.totalBytes, 300)
        XCTAssertTrue(viewModel.results.isEmpty)

        viewModel.confirm()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.state, .completed)
        XCTAssertEqual(viewModel.count(.damaged), 1)
        viewModel.resultFilter = .problems
        XCTAssertEqual(viewModel.filteredResults, Array(results.dropFirst()))

        let export = viewModel.exportText(now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(export.contains("전체 검사"))
        XCTAssertTrue(export.contains("[손상] /사진/2.jpg — 설명"))
        XCTAssertTrue(export.contains("검사하지 못한 항목 2개"))
        XCTAssertFalse(export.contains("drive-id"))
    }

    func testSizeLevelRunsWithoutConfirmation() async {
        let results = [result(0, .ok), result(1, .ok), result(2, .ok)]
        let viewModel = viewModel { _ in results }
        viewModel.level = .size
        viewModel.select(folder)
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.state, .completed)
        XCTAssertEqual(viewModel.lastRunLevel, .size)
    }

    func testCancelKeepsCheckedFiles() async {
        let partial = [result(0, .ok)]
        let viewModel = viewModel { _ in
            try? await Task.sleep(for: .seconds(30))
            return partial
        }
        viewModel.select(folder)
        viewModel.start()
        await viewModel.waitUntilFinished()
        viewModel.confirm()
        viewModel.cancel()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.state, .cancelled)
        XCTAssertEqual(viewModel.results, partial)
    }

    func testResetDropsLateResults() async {
        let late = [result(0, .ok)]
        let viewModel = viewModel { _ in
            try? await Task.sleep(for: .milliseconds(50))
            return late
        }
        viewModel.level = .size
        viewModel.select(folder)
        viewModel.start()
        viewModel.reset()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(viewModel.state, .idle)
        XCTAssertNil(viewModel.target)
        XCTAssertTrue(viewModel.results.isEmpty)
    }

    func testFailureShowsError() async {
        struct Failure: Error {}
        let viewModel = viewModel { _ in throw Failure() }
        viewModel.level = .size
        viewModel.select(folder)
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.state, .failed)
        XCTAssertNotNil(viewModel.errorMessage)
    }
}
