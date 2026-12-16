import Foundation
import VaultCore
import VaultUI
import XCTest

@MainActor
final class ArchiveExtractViewModelTests: XCTestCase {
    private actor Recorder {
        var request: ArchiveExtractRequest?
        var encodings: [ArchiveNameEncoding] = []
        var isClosed = false

        func record(_ request: ArchiveExtractRequest) { self.request = request }
        func record(_ encoding: ArchiveNameEncoding) { encodings.append(encoding) }
        func close() { isClosed = true }
    }

    private let entries = [
        ArchiveEntrySummary(path: "바다.jpg", uncompressedSize: 100),
        ArchiveEntrySummary(path: "메모/산.txt", uncompressedSize: 200),
    ]

    private func makeViewModel(
        entries: [ArchiveEntrySummary],
        recorder: Recorder = Recorder(),
        extract: @escaping @Sendable () async throws -> Int = { 2 }
    ) -> ArchiveExtractViewModel {
        ArchiveExtractViewModel(
            item: VaultBrowserItem(id: "a", name: "여행.zip", isDirectory: false, size: 1_000, path: "/여행.zip"),
            actions: ArchiveExtractActions(
                maxExpandedBytes: 1_000,
                loadEntries: { _, encoding, _ in
                    await recorder.record(encoding)
                    return entries
                },
                extract: { request, progress in
                    await recorder.record(request)
                    await progress(ArchiveExtractProgress(step: .extracting, fraction: 0.5))
                    return try await extract()
                },
                close: { await recorder.close() }
            )
        )
    }

    func testExtractPassesChosenOptions() async {
        let recorder = Recorder()
        let viewModel = makeViewModel(entries: entries, recorder: recorder)
        XCTAssertFalse(viewModel.canStart)
        viewModel.encoding = .cp949
        await viewModel.loadEntries()
        XCTAssertEqual(viewModel.plan?.targetFolderName, "여행")

        viewModel.folderChoice = .customName
        XCTAssertFalse(viewModel.canStart)
        viewModel.customFolderName = "a/b"
        XCTAssertFalse(viewModel.canStart)
        viewModel.customFolderName = "새 폴더"
        XCTAssertTrue(viewModel.canStart)

        viewModel.start()
        XCTAssertFalse(viewModel.canStart)
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.startedFileCount, 2)
        XCTAssertNil(viewModel.progress)
        let request = await recorder.request
        XCTAssertEqual(request?.encoding, .cp949)
        XCTAssertEqual(request?.wrapMode, .custom("새 폴더"))
        let encodings = await recorder.encodings
        XCTAssertEqual(encodings, [.cp949])
    }

    func testUnsafeEncryptedAndLargeArchivesCannotStart() async {
        let blocked = [
            ArchiveEntrySummary(path: "../탈출.txt", uncompressedSize: 1),
            ArchiveEntrySummary(path: "비밀.txt", uncompressedSize: 1, isEncrypted: true),
            ArchiveEntrySummary(path: "큰파일.bin", uncompressedSize: 1_001),
        ]
        for entry in blocked {
            let viewModel = makeViewModel(entries: [entry])
            await viewModel.loadEntries()
            XCTAssertNotNil(viewModel.issue)
            XCTAssertFalse(viewModel.canStart)
        }
    }

    func testCancelIsSilentAndFailureShowsMessage() async {
        let cancelled = makeViewModel(entries: entries) {
            try await Task.sleep(for: .seconds(30))
            return 0
        }
        await cancelled.loadEntries()
        cancelled.start()
        cancelled.cancel()
        await cancelled.waitUntilFinished()
        XCTAssertNil(cancelled.errorMessage)
        XCTAssertNil(cancelled.startedFileCount)
        XCTAssertTrue(cancelled.canStart)

        let failing = makeViewModel(entries: entries) { throw ArchiveExtractUserError(message: "실패 안내") }
        await failing.loadEntries()
        failing.start()
        await failing.waitUntilFinished()
        XCTAssertEqual(failing.errorMessage, "실패 안내")
        XCTAssertNil(failing.startedFileCount)
    }
}
