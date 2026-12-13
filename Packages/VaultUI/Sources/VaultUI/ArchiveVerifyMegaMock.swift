import Foundation

/// 목 M7 액션입니다. 실제 압축 해제·검증·MEGA 연결 없이 화면 흐름만 검증합니다.
///
/// 실연동은 코디네이터가 `VaultArchive`/검증/MEGA 어댑터로 같은 클로저들을
/// 채워 넣습니다. 목 비밀번호는 어디에도 기록하지 않습니다.
public extension ArchiveVerifyMegaActions {
    /// 프리뷰와 테스트용 목 액션입니다.
    static var mock: ArchiveVerifyMegaActions {
        let megaBox = MockMegaBox()
        return ArchiveVerifyMegaActions(
            loadArchivePreview: { _ in ArchiveVerifyMegaMockData.archiveEntries },
            startExtraction: { _, progress in
                let steps: [(ArchiveExtractPhase, Double)] = [
                    (.receiving, 0.15),
                    (.checking, 0.3),
                    (.password, 0.4),
                    (.extracting, 0.7),
                    (.tidying, 0.85),
                    (.uploading, 1),
                ]
                for (phase, fraction) in steps {
                    try await Task.sleep(for: .milliseconds(60))
                    await progress(
                        ArchiveExtractProgress(
                            phase: phase,
                            fraction: fraction,
                            currentEntryName: phase == .extracting ? "사진/바다.jpg" : nil
                        )
                    )
                }
            },
            runVerification: { _, progress in
                let results = ArchiveVerifyMegaMockData.integrityResults
                for (index, result) in results.enumerated() {
                    try await Task.sleep(for: .milliseconds(30))
                    await progress(
                        IntegrityVerifyProgress(
                            checkedCount: index + 1,
                            totalCount: results.count,
                            currentPath: result.path
                        )
                    )
                }
                return results
            },
            megaSnapshot: { await megaBox.snapshot() },
            connectMega: { await megaBox.connect() },
            disconnectMega: { await megaBox.disconnect() },
            startMegaMigration: { ids in await megaBox.start(itemIDs: ids) },
            pauseMegaMigration: { await megaBox.setPaused(true) },
            resumeMegaMigration: { await megaBox.setPaused(false) },
            retryMegaItem: { id in await megaBox.retry(itemID: id) },
            retryFailedMegaItems: { await megaBox.retryFailed() }
        )
    }
}

/// 목 MEGA 상태 상자입니다. 명령에 따라 스냅샷이 바뀌는 모습만 흉내 냅니다.
actor MockMegaBox {
    private var current = ArchiveVerifyMegaMockData.megaSnapshot

    func snapshot() -> MegaMigrationSnapshot {
        current
    }

    func connect() {
        current.connection = .connected
        current.accountLabel = "목 계정"
    }

    func disconnect() {
        current.connection = .disconnected
        current.accountLabel = nil
        current.isPaused = false
    }

    func start(itemIDs: [String]) {
        current.isPaused = false
        for index in current.items.indices where itemIDs.contains(current.items[index].id) {
            if current.items[index].state != .waitingQuota {
                current.items[index].state = .running
                current.items[index].progress = max(current.items[index].progress, 0.5)
                current.items[index].errorMessage = nil
            }
        }
    }

    func setPaused(_ paused: Bool) {
        current.isPaused = paused
        for index in current.items.indices {
            if paused, current.items[index].state == .running {
                current.items[index].state = .paused
            } else if !paused, current.items[index].state == .paused {
                current.items[index].state = .running
            }
        }
    }

    func retry(itemID: String) {
        for index in current.items.indices where current.items[index].id == itemID {
            current.items[index].state = .running
            current.items[index].progress = 0.5
            current.items[index].errorMessage = nil
        }
    }

    func retryFailed() {
        for index in current.items.indices where current.items[index].state == .failed {
            current.items[index].state = .running
            current.items[index].progress = 0.5
            current.items[index].errorMessage = nil
        }
    }
}

/// 목 M7 데이터입니다. 세 화면의 상태를 프리뷰에서 한눈에 확인할 수 있습니다.
enum ArchiveVerifyMegaMockData {
    static var archiveSource: ArchiveExtractSource {
        ArchiveExtractSource(
            id: "mock-archive",
            name: "여행 사진 모음.zip",
            sizeBytes: 52_000_000,
            isPasswordProtected: true
        )
    }

    static var archiveEntries: [ArchivePreviewEntry] {
        [
            ArchivePreviewEntry(id: "mock-entry-dir", path: "사진", isDirectory: true),
            ArchivePreviewEntry(
                id: "mock-entry-1",
                path: "사진/바다.jpg",
                sizeBytes: 3_800_000,
                isEncrypted: true
            ),
            ArchivePreviewEntry(
                id: "mock-entry-2",
                path: "사진/산.jpg",
                sizeBytes: 4_100_000,
                isEncrypted: true
            ),
            ArchivePreviewEntry(
                id: "mock-entry-3",
                path: "메모.txt",
                sizeBytes: 2_400,
                isEncrypted: true
            ),
        ]
    }

    static var integrityResults: [IntegrityResultEntry] {
        [
            IntegrityResultEntry(id: "mock-verify-1", path: "/사진/바다.jpg", status: .ok),
            IntegrityResultEntry(id: "mock-verify-2", path: "/사진/산.jpg", status: .ok),
            IntegrityResultEntry(
                id: "mock-verify-3",
                path: "/문서/보고서.pdf",
                status: .missing,
                detail: "보관함에서 찾을 수 없어요."
            ),
            IntegrityResultEntry(
                id: "mock-verify-4",
                path: "/문서/메모.txt",
                status: .mismatch,
                detail: "크기가 기록과 달라요."
            ),
            IntegrityResultEntry(
                id: "mock-verify-5",
                path: "/백업.zip",
                status: .error,
                detail: "읽는 중 오류가 생겼어요."
            ),
        ]
    }

    static var megaSnapshot: MegaMigrationSnapshot {
        MegaMigrationSnapshot(
            connection: .connected,
            accountLabel: "목 계정",
            items: [
                MegaMigrationItem(
                    id: "mock-mega-folder",
                    name: "사진",
                    path: "/사진",
                    isDirectory: true,
                    sizeBytes: 128_000_000,
                    state: .running,
                    progress: 0.4
                ),
                MegaMigrationItem(
                    id: "mock-mega-root-file",
                    name: "메모.txt",
                    path: "/메모.txt",
                    sizeBytes: 2_400,
                    state: .waiting
                ),
                MegaMigrationItem(
                    id: "mock-mega-nested",
                    name: "바다.jpg",
                    path: "/사진/바다.jpg",
                    sizeBytes: 3_800_000,
                    state: .completed,
                    progress: 1
                ),
                MegaMigrationItem(
                    id: "mock-mega-quota",
                    name: "영상.mp4",
                    path: "/영상.mp4",
                    sizeBytes: 256_000_000,
                    state: .waitingQuota,
                    progress: 0.2
                ),
                MegaMigrationItem(
                    id: "mock-mega-failed",
                    name: "백업.zip",
                    path: "/백업.zip",
                    sizeBytes: 52_000_000,
                    state: .failed,
                    progress: 0.1,
                    errorMessage: "연결이 끊겨 가져오지 못했어요."
                ),
            ],
            isPaused: false,
            quotaWaitUntil: Date().addingTimeInterval(180)
        )
    }

    /// 미리보기까지 불러온 목 압축 해제 뷰 모델입니다.
    @MainActor
    static func archiveViewModel() -> ArchiveExtractViewModel {
        let viewModel = ArchiveExtractViewModel()
        viewModel.configure(source: archiveSource)
        return viewModel
    }

    @MainActor
    static func integrityViewModel() -> IntegrityVerifyViewModel {
        IntegrityVerifyViewModel()
    }

    @MainActor
    static func megaViewModel() -> MegaMigrationViewModel {
        MegaMigrationViewModel()
    }
}
