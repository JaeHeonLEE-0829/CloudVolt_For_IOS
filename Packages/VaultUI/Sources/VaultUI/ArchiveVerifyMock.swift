import Foundation

/// 목 M7 액션입니다. 실제 압축 해제·검증 없이 화면 흐름만 검증합니다.
///
/// 실연동은 코디네이터가 `VaultArchive`/검증 어댑터로 같은 클로저들을
/// 채워 넣습니다. 목 비밀번호는 어디에도 기록하지 않습니다.
public extension ArchiveVerifyActions {
    /// 프리뷰와 테스트용 목 액션입니다.
    static var mock: ArchiveVerifyActions {
        ArchiveVerifyActions(
            loadArchivePreview: { _ in ArchiveVerifyMockData.archiveEntries },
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
                let results = ArchiveVerifyMockData.integrityResults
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
            }
        )
    }
}

/// 목 M7 데이터입니다. 두 화면의 상태를 프리뷰에서 한눈에 확인할 수 있습니다.
enum ArchiveVerifyMockData {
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
}
