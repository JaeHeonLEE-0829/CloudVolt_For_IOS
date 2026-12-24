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
        var attempts: [String] = []

        func record(_ request: ArchiveExtractRequest) { self.request = request }
        func record(_ encoding: ArchiveNameEncoding) { encodings.append(encoding) }
        func close() { isClosed = true }
        func record(attempt: String) { attempts.append(attempt) }
    }

    private actor SecretStore: SecretStoring {
        private var values: [String: String] = [:]

        func secret(forKey key: String) -> String? { values[key] }
        func setSecret(_ secret: String?, forKey key: String) { values[key] = secret }
    }

    private let entries = [
        ArchiveEntrySummary(path: "바다.jpg", uncompressedSize: 100),
        ArchiveEntrySummary(path: "메모/산.txt", uncompressedSize: 200),
    ]

    private func makeViewModel(
        entries: [ArchiveEntrySummary],
        recorder: Recorder = Recorder(),
        vault: ArchivePasswordVault = ArchivePasswordVault(store: SecretStore()),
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
                passwordVault: vault,
                unlock: { _, password in
                    await recorder.record(attempt: password)
                    return password == "맞음"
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

    private let lockedEntries = [
        ArchiveEntrySummary(path: "빈파일.txt", isEncrypted: true),
        ArchiveEntrySummary(path: "비밀.txt", uncompressedSize: 1, isEncrypted: true),
    ]

    func testSavedPasswordOpensLockedArchive() async throws {
        let recorder = Recorder()
        let vault = ArchivePasswordVault(store: SecretStore())
        try await vault.add(label: "회사", password: "맞음")
        try await vault.add(label: "사진", password: "다름")
        let viewModel = makeViewModel(entries: lockedEntries, recorder: recorder, vault: vault)
        await viewModel.loadEntries()
        XCTAssertTrue(viewModel.openedWithSavedPassword)
        XCTAssertFalse(viewModel.needsPassword)
        XCTAssertTrue(viewModel.canStart)
        // 인코딩을 바꿔 다시 읽어도 또 시도하지 않습니다.
        await viewModel.loadEntries()
        let attempts = await recorder.attempts
        XCTAssertEqual(attempts, ["다름", "맞음"])
        let labels = try await vault.list()
        XCTAssertEqual(labels, ["회사", "사진"])
    }

    func testTypedPasswordIsRetriedAndSaved() async throws {
        let recorder = Recorder()
        let vault = ArchivePasswordVault(store: SecretStore())
        try await vault.add(label: "여행", password: "다름")
        let viewModel = makeViewModel(entries: lockedEntries, recorder: recorder, vault: vault)
        await viewModel.loadEntries()
        XCTAssertTrue(viewModel.needsPassword)
        XCTAssertFalse(viewModel.canStart)
        // 이미 있는 이름과 겹치지 않는 이름을 먼저 채워 둡니다.
        XCTAssertEqual(viewModel.passwordName, "여행 (1)")

        viewModel.password = "틀림"
        viewModel.savesPassword = true
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertNotNil(viewModel.passwordIssue)
        XCTAssertNil(viewModel.startedFileCount)
        var labels = try await vault.list()
        XCTAssertEqual(labels, ["여행"])

        viewModel.password = "맞음"
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertNil(viewModel.passwordIssue)
        XCTAssertEqual(viewModel.startedFileCount, 2)
        XCTAssertEqual(viewModel.password, "")
        labels = try await vault.list()
        XCTAssertEqual(labels, ["여행 (1)", "여행"])
    }

    func testFailedSaveStillExtracts() async throws {
        let vault = ArchivePasswordVault(store: SecretStore())
        try await vault.add(label: "여행", password: "다름")
        let viewModel = makeViewModel(entries: lockedEntries, vault: vault)
        await viewModel.loadEntries()
        viewModel.password = "맞음"
        viewModel.savesPassword = true
        viewModel.passwordName = "여행"
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.startedFileCount, 2)
        XCTAssertNotNil(viewModel.passwordIssue)
        let kept = try await vault.password(label: "여행")
        XCTAssertEqual(kept, "다름")
    }

    func testUnsafeAndLargeArchivesCannotStart() async {
        let blocked = [
            ArchiveEntrySummary(path: "../탈출.txt", uncompressedSize: 1),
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

    func testNamesLockedArchiveIsReadAgainAfterThePassword() async {
        let gate = Recorder()
        let real = entries
        let viewModel = ArchiveExtractViewModel(
            item: VaultBrowserItem(id: "a", name: "여행.7z", isDirectory: false, size: 1_000, path: "/여행.7z"),
            actions: ArchiveExtractActions(
                maxExpandedBytes: 1_000,
                loadEntries: { _, _, _ in
                    await gate.attempts.contains("맞음")
                        ? real
                        : [ArchiveEntrySummary(path: "잠김", uncompressedSize: 1, isEncrypted: true)]
                },
                passwordVault: ArchivePasswordVault(store: SecretStore()),
                unlock: { _, password in
                    await gate.record(attempt: password)
                    return password == "맞음"
                },
                extract: { _, _ in 2 },
                close: {}
            )
        )
        await viewModel.loadEntries()
        XCTAssertTrue(viewModel.needsPassword)
        viewModel.password = "틀림"
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertNil(viewModel.startedFileCount)
        XCTAssertTrue(viewModel.needsPassword)
        viewModel.password = "맞음"
        viewModel.start()
        await viewModel.waitUntilFinished()
        XCTAssertEqual(viewModel.entries, real)
        XCTAssertEqual(viewModel.startedFileCount, 2)
    }
}
