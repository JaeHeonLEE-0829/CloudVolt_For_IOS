import Foundation
import VaultUI
import XCTest

@MainActor
final class ArchiveVerifyViewModelTests: XCTestCase {
    /// 액션 경계로 넘어간 값을 기록하는 상자입니다.
    actor Recorder {
        var extractRequest: ArchiveExtractRequest?

        func record(request: ArchiveExtractRequest) { extractRequest = request }
    }

    private var source: ArchiveExtractSource {
        ArchiveExtractSource(
            id: "archive-1",
            name: "백업.zip",
            sizeBytes: 1_000,
            isPasswordProtected: true
        )
    }

    private var entries: [ArchivePreviewEntry] {
        [
            ArchivePreviewEntry(id: "dir", path: "사진", isDirectory: true),
            ArchivePreviewEntry(id: "a", path: "사진/바다.jpg", sizeBytes: 100, isEncrypted: true),
            ArchivePreviewEntry(id: "b", path: "사진/산.jpg", sizeBytes: 200, isEncrypted: true),
        ]
    }

    private func archiveViewModel(
        actions: ArchiveVerifyActions = .mock,
        source: ArchiveExtractSource? = nil
    ) -> ArchiveExtractViewModel {
        let viewModel = ArchiveExtractViewModel(actions: actions)
        viewModel.configure(source: source ?? self.source)
        return viewModel
    }

    // MARK: - 압축 해제 검증

    func testArchiveValidationBlocksStartUntilPreviewAndPassword() async {
        let actions = ArchiveVerifyActions(
            loadArchivePreview: { [entries] _ in entries }
        )
        let viewModel = ArchiveExtractViewModel(actions: actions)

        XCTAssertFalse(viewModel.canStart)
        XCTAssertTrue(viewModel.validationIssues.contains { $0.contains("먼저 선택") })

        viewModel.configure(source: source)
        XCTAssertTrue(viewModel.validationIssues.contains { $0.contains("미리보기") })

        await viewModel.loadPreview()
        XCTAssertTrue(viewModel.previewLoaded)
        XCTAssertTrue(viewModel.requiresPassword)
        XCTAssertTrue(viewModel.validationIssues.contains { $0.contains("비밀번호") })
        XCTAssertFalse(viewModel.canStart)

        viewModel.password = "암호"
        XCTAssertTrue(viewModel.canStart)
    }

    func testArchiveValidationRejectsUnsafeAndConflictingEntries() async {
        let unsafe = [
            ArchivePreviewEntry(id: "x", path: "../탈출.txt", sizeBytes: 1),
            ArchivePreviewEntry(id: "y", path: "사진/바다.jpg", sizeBytes: 1),
            ArchivePreviewEntry(id: "z", path: "사진/바다.JPG", sizeBytes: 1),
        ]
        let actions = ArchiveVerifyActions(loadArchivePreview: { _ in unsafe })
        let viewModel = archiveViewModel(
            actions: actions,
            source: ArchiveExtractSource(id: "a", name: "a.zip", sizeBytes: 1)
        )
        await viewModel.loadPreview()

        XCTAssertEqual(viewModel.unsafeEntryCount, 1)
        XCTAssertTrue(viewModel.hasNormalizedNameConflict)
        XCTAssertFalse(viewModel.canStart)
    }

    func testArchiveDestinationFolderNameModes() async {
        let actions = ArchiveVerifyActions(
            loadArchivePreview: { [entries] _ in entries }
        )
        let viewModel = archiveViewModel(actions: actions)
        await viewModel.loadPreview()

        // 단일 루트 폴더면 자동 모드는 그 폴더를 그대로 씁니다.
        XCTAssertEqual(viewModel.destinationFolderName, "사진")

        viewModel.wrapMode = .customName
        XCTAssertNil(viewModel.destinationFolderName)
        viewModel.password = "암호"
        XCTAssertFalse(viewModel.canStart)
        viewModel.customFolderName = "  새 폴더  "
        XCTAssertEqual(viewModel.destinationFolderName, "새 폴더")
        XCTAssertTrue(viewModel.canStart)

        viewModel.customFolderName = "a/b"
        XCTAssertFalse(viewModel.canStart)

        viewModel.wrapMode = .none
        XCTAssertNil(viewModel.destinationFolderName)
        XCTAssertTrue(viewModel.canStart)
    }

    func testArchiveStartReportsPhasesAndClearsPassword() async {
        let recorder = Recorder()
        let actions = ArchiveVerifyActions(
            loadArchivePreview: { [entries] _ in entries },
            startExtraction: { request, progress in
                await recorder.record(request: request)
                await progress(ArchiveExtractProgress(phase: .extracting, fraction: 0.5))
                await progress(ArchiveExtractProgress(phase: .uploading, fraction: 1))
            }
        )
        let viewModel = archiveViewModel(actions: actions)
        await viewModel.loadPreview()
        viewModel.encoding = .cp949
        viewModel.conflictPolicy = .keepBoth
        viewModel.originalDisposition = .trash
        viewModel.password = "비밀암호"
        viewModel.savePasswordToVault = true

        viewModel.start()
        await viewModel.waitUntilFinished()

        XCTAssertEqual(viewModel.phase, .completed)
        XCTAssertEqual(viewModel.progress, 1, accuracy: 0.001)
        XCTAssertEqual(viewModel.password, "")
        let request = await recorder.extractRequest
        XCTAssertEqual(request?.encoding, .cp949)
        XCTAssertEqual(request?.conflictPolicy, .keepBoth)
        XCTAssertEqual(request?.originalDisposition, .trash)
        XCTAssertEqual(request?.destinationFolderName, "사진")
        XCTAssertEqual(request?.savePasswordToVault, true)
        // 가린 요약에는 평문 비밀번호가 없어야 합니다.
        XCTAssertFalse(request?.redactedSummary.contains("비밀암호") ?? true)
    }

    func testArchiveCancelAndFailure() async {
        let slowActions = ArchiveVerifyActions(
            loadArchivePreview: { [entries] _ in entries },
            startExtraction: { _, _ in
                try await Task.sleep(for: .seconds(30))
            }
        )
        let viewModel = archiveViewModel(actions: slowActions)
        await viewModel.loadPreview()
        viewModel.password = "암호"
        viewModel.start()
        viewModel.cancel()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.phase, .cancelled)
        XCTAssertEqual(viewModel.password, "")

        struct ExtractError: Error {}
        let failingActions = ArchiveVerifyActions(
            loadArchivePreview: { [entries] _ in entries },
            startExtraction: { _, _ in throw ExtractError() }
        )
        let failing = archiveViewModel(actions: failingActions)
        await failing.loadPreview()
        failing.password = "틀린암호"
        failing.start()
        await failing.waitUntilFinished()
        XCTAssertEqual(failing.phase, .failed)
        XCTAssertNotNil(failing.errorMessage)
        XCTAssertFalse(failing.errorMessage?.contains("틀린암호") ?? true)
    }

    func testArchiveMockActionsComplete() async {
        let viewModel = archiveViewModel(
            source: ArchiveExtractSource(
                id: "mock",
                name: "목.zip",
                sizeBytes: 1,
                isPasswordProtected: true
            )
        )
        await viewModel.loadPreview()
        XCTAssertFalse(viewModel.entries.isEmpty)
        viewModel.password = "암호"
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.phase, .completed)
    }
}
