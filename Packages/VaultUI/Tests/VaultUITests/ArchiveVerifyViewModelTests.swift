import Foundation
import VaultUI
import XCTest

@MainActor
final class ArchiveVerifyViewModelTests: XCTestCase {
    /// 액션 경계로 넘어간 값을 기록하는 상자입니다.
    actor Recorder {
        var verifyLevel: IntegrityVerifyLevel?

        func record(level: IntegrityVerifyLevel) { verifyLevel = level }
    }

    // MARK: - 무결성 검증

    func testIntegrityRunSummaryFilterAndExport() async {
        let recorder = Recorder()
        let results = [
            IntegrityResultEntry(id: "1", path: "/a.txt", status: .ok),
            IntegrityResultEntry(id: "2", path: "/b.txt", status: .missing),
            IntegrityResultEntry(id: "3", path: "/c.txt", status: .mismatch),
            IntegrityResultEntry(id: "4", path: "/d.txt", status: .error, detail: "읽기 오류"),
        ]
        let actions = ArchiveVerifyActions(
            runVerification: { level, progress in
                await recorder.record(level: level)
                await progress(
                    IntegrityVerifyProgress(checkedCount: 4, totalCount: 4)
                )
                return results
            }
        )
        let viewModel = IntegrityVerifyViewModel(actions: actions)
        viewModel.level = .download
        viewModel.run()
        await viewModel.waitUntilFinished()

        XCTAssertEqual(viewModel.state, .completed)
        XCTAssertEqual(viewModel.lastRunLevel, .download)
        XCTAssertEqual(viewModel.progress, 1, accuracy: 0.001)
        XCTAssertEqual(viewModel.summary.okCount, 1)
        XCTAssertEqual(viewModel.summary.problemCount, 3)
        let recordedLevel = await recorder.verifyLevel
        XCTAssertEqual(recordedLevel, .download)

        viewModel.resultFilter = .problems
        XCTAssertEqual(viewModel.filteredResults.map(\.id), ["2", "3", "4"])
        viewModel.resultFilter = .ok
        XCTAssertEqual(viewModel.filteredResults.map(\.id), ["1"])

        let export = viewModel.exportText(now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(export.contains("다운로드 검증"))
        XCTAssertTrue(export.contains("[정상] /a.txt"))
        XCTAssertTrue(export.contains("[누락] /b.txt"))
        XCTAssertTrue(export.contains("[오류] /d.txt — 읽기 오류"))
    }

    func testIntegrityCancelKeepsState() async {
        let actions = ArchiveVerifyActions(
            runVerification: { _, _ in
                try await Task.sleep(for: .seconds(30))
                return []
            }
        )
        let viewModel = IntegrityVerifyViewModel(actions: actions)
        viewModel.run()
        XCTAssertTrue(viewModel.isRunning)
        XCTAssertFalse(viewModel.canRun)
        viewModel.cancel()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.state, .cancelled)
        XCTAssertTrue(viewModel.results.isEmpty)
    }

    func testIntegrityLevelDescriptionsAreKorean() {
        for level in IntegrityVerifyLevel.allCases {
            XCTAssertFalse(level.koreanTitle.isEmpty)
            XCTAssertFalse(level.koreanDescription.isEmpty)
        }
    }
}
