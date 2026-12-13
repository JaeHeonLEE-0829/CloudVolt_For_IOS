import Foundation
import VaultCore

/// 목 전송 데이터입니다. 업로드·다운로드 배치와 충돌 항목을 담습니다.
enum TransferMockData {
    /// 업로드·다운로드 배치와 충돌(`asking`) 항목을 담은 샘플입니다.
    static func snapshot(now: Date = Date()) -> TransferQueueSnapshot {
        let uploadBatchID = "mock-transfer-upload"
        let downloadBatchID = "mock-transfer-download"
        return TransferQueueSnapshot(
            batches: [
                TransferBatch(
                    id: uploadBatchID,
                    direction: .upload,
                    title: "사진 올리기",
                    state: .running,
                    items: uploadItems(batchID: uploadBatchID, now: now),
                    createdAt: now.addingTimeInterval(-300)
                ),
                TransferBatch(
                    id: downloadBatchID,
                    direction: .download,
                    title: "백업 내려받기",
                    state: .asking,
                    items: downloadItems(batchID: downloadBatchID, now: now),
                    createdAt: now.addingTimeInterval(-120)
                ),
            ],
            perfLevel: .normal,
            uploadLimitBytesPerSecond: nil,
            downloadLimitBytesPerSecond: nil,
            isPaused: false
        )
    }

    private static func uploadItems(batchID: String, now: Date) -> [TransferItem] {
        [
            item(
                id: "mock-upload-photo", batchID: batchID, direction: .upload,
                name: "여행 사진.jpg", relativePath: "사진/여행 사진.jpg",
                totalBytes: 8_400_000, transferredBytes: 3_360_000,
                state: .waiting, now: now
            ),
            item(
                id: "mock-upload-video", batchID: batchID, direction: .upload,
                name: "바다 영상.mov", relativePath: "사진/바다 영상.mov",
                totalBytes: 96_000_000, transferredBytes: 0,
                state: .waiting, now: now
            ),
            item(
                id: "mock-upload-done", batchID: batchID, direction: .upload,
                name: "메모.txt", relativePath: "메모.txt",
                totalBytes: 12_000, transferredBytes: 12_000,
                state: .done, now: now
            ),
        ]
    }

    private static func downloadItems(batchID: String, now: Date) -> [TransferItem] {
        [
            item(
                id: "mock-download-archive", batchID: batchID, direction: .download,
                name: "백업.zip", relativePath: "백업/백업.zip",
                totalBytes: 48_000_000, transferredBytes: 12_000_000,
                state: .paused, now: now
            ),
            item(
                id: "mock-download-failed", batchID: batchID, direction: .download,
                name: "계약서.pdf", relativePath: "문서/계약서.pdf",
                totalBytes: 2_400_000, transferredBytes: 400_000,
                state: .failed, attemptCount: 2,
                errorMessage: "네트워크 연결이 끊겼어요.", now: now
            ),
            // 충돌 항목이 있는 배치는 해결될 때까지 시작하지 않으므로
            // 업로드 진행이 보이도록 다운로드 배치에 둡니다.
            item(
                id: "mock-download-conflict", batchID: batchID, direction: .download,
                name: "보고서.pdf", relativePath: "문서/보고서.pdf",
                totalBytes: 1_200_000, transferredBytes: 0,
                state: .asking, now: now
            ),
        ]
    }

    // 목 항목 생성 헬퍼라 계약 필드를 그대로 받습니다.
    // swiftlint:disable:next function_parameter_count
    private static func item(
        id: String,
        batchID: String,
        direction: TransferDirection,
        name: String,
        relativePath: String,
        totalBytes: Int64,
        transferredBytes: Int64,
        state: TransferItemState,
        attemptCount: Int = 0,
        errorMessage: String? = nil,
        now: Date
    ) -> TransferItem {
        TransferItem(
            id: id,
            batchID: batchID,
            direction: direction,
            name: name,
            relativePath: relativePath,
            isDirectory: false,
            totalBytes: totalBytes,
            transferredBytes: transferredBytes,
            state: state,
            priority: .normal,
            attemptCount: attemptCount,
            errorMessage: errorMessage,
            createdAt: now.addingTimeInterval(-300),
            completedAt: state == .done ? now.addingTimeInterval(-60) : nil
        )
    }
}

/// 청크 단위로 쉬며 진행을 보고하는 목 실행기입니다.
/// 실제 코어 엔진을 구동하므로 일시정지·취소·재시도가 그대로 동작합니다.
struct MockTransferExecutor: TransferExecuting {
    func transfer(
        item: TransferItem,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        var transferred = item.transferredBytes
        let chunk = max(item.totalBytes / 16, 1)
        while transferred < item.totalBytes {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(150))
            transferred = min(transferred + chunk, item.totalBytes)
            await progress(transferred)
        }
    }
}

/// 목 엔진 박스입니다. 첫 접근 때 샘플 배치를 한 번만 적재합니다.
actor MockTransferEngineBox {
    private let engine = TransferEngine(executor: MockTransferExecutor())
    private var isSeeded = false

    func withEngine<T: Sendable>(
        _ body: @Sendable (TransferEngine) async -> T
    ) async -> T {
        if !isSeeded {
            isSeeded = true
            for batch in TransferMockData.snapshot().batches {
                await engine.enqueue(batch: batch)
            }
        }
        return await body(engine)
    }
}
