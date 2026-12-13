import Foundation
import VaultCore
import XCTest

final class BrowserMoveJobTests: XCTestCase {
    private func item(
        _ id: String,
        _ name: String,
        directory: Bool = false,
        size: Int64 = 0,
        path: String? = nil
    ) -> VaultBrowserItem {
        VaultBrowserItem(
            id: id,
            name: name,
            isDirectory: directory,
            size: size,
            path: path ?? "/" + name
        )
    }

    func testJobProgressPauseResumeAndCompletion() throws {
        var job = VaultJob.make(
            operation: .move,
            items: [item("1", "a.txt"), item("2", "b.txt"), item("3", "c.txt")],
            destinationPath: "/대상",
            destinationItems: [],
            policy: .keepBoth,
            now: Date(timeIntervalSince1970: 100)
        )
        XCTAssertEqual(job.state, .ready)
        XCTAssertEqual(job.progress, 0)
        XCTAssertTrue(job.canResume)

        XCTAssertTrue(job.start())
        XCTAssertEqual(job.beginNextEntry()?.id, "1")
        job.markDone(itemID: "1")
        XCTAssertEqual(job.doneCount, 1)
        XCTAssertEqual(job.progress, 1.0 / 3.0, accuracy: 0.0001)

        // 처리 중 항목을 둔 채 멈추면 그 항목은 대기로 돌아갑니다.
        XCTAssertEqual(job.beginNextEntry()?.id, "2")
        XCTAssertTrue(job.pause())
        XCTAssertEqual(job.state, .paused)
        XCTAssertNil(job.beginNextEntry())
        XCTAssertEqual(job.entries[1].status, .pending)

        XCTAssertTrue(job.start())
        XCTAssertEqual(job.beginNextEntry()?.id, "2")
        job.markDone(itemID: "2")
        XCTAssertEqual(job.beginNextEntry()?.id, "3")
        job.markDone(itemID: "3")
        XCTAssertEqual(job.state, .completed)
        XCTAssertEqual(job.progress, 1)
        XCTAssertFalse(job.start())
        XCTAssertFalse(job.cancel())
    }

    func testJobConflictNamingMergeAndCancel() {
        let job = VaultJob.make(
            operation: .copy,
            items: [
                item("1", "폴더", directory: true),
                item("2", "파일.txt"),
                item("3", "새파일.txt"),
            ],
            destinationPath: "/대상",
            destinationItems: [
                item("d1", "폴더", directory: true, path: "/대상/폴더"),
                item("d2", "파일.txt", path: "/대상/파일.txt"),
            ],
            policy: .merge
        )
        XCTAssertTrue(job.entries[0].mergesIntoFolder)
        XCTAssertEqual(job.entries[1].destinationName, "파일 (1).txt")
        XCTAssertFalse(job.entries[1].mergesIntoFolder)
        XCTAssertEqual(job.entries[2].destinationName, "새파일.txt")

        var cancellable = job
        XCTAssertTrue(cancellable.start())
        _ = cancellable.beginNextEntry()
        XCTAssertTrue(cancellable.cancel())
        XCTAssertEqual(cancellable.state, .cancelled)
        XCTAssertEqual(cancellable.remainingCount, 0)
        XCTAssertTrue(cancellable.entries.allSatisfy { $0.status == .skipped })
    }

    func testJobFailureAndRetryFailed() {
        var job = VaultJob.make(
            operation: .move,
            items: [item("1", "a.txt"), item("2", "b.txt")],
            destinationPath: "/대상",
            destinationItems: [],
            policy: .keepBoth
        )
        XCTAssertTrue(job.start())
        _ = job.beginNextEntry()
        job.markFailed(itemID: "1", message: "네트워크 문제로 옮기지 못했어요.")
        _ = job.beginNextEntry()
        job.markDone(itemID: "2")
        XCTAssertEqual(job.state, .failed)
        XCTAssertEqual(job.failedCount, 1)

        XCTAssertTrue(job.retryFailed())
        XCTAssertEqual(job.state, .paused)
        XCTAssertEqual(job.entries[0].status, .pending)
        XCTAssertNil(job.entries[0].failureMessage)
        XCTAssertTrue(job.start())
        _ = job.beginNextEntry()
        job.markDone(itemID: "1")
        XCTAssertEqual(job.state, .completed)
    }

    func testJobCodableRoundTripForResume() throws {
        var job = VaultJob.make(
            operation: .move,
            items: [item("1", "a.txt"), item("2", "b.txt")],
            destinationPath: "/대상",
            destinationItems: [],
            policy: .merge,
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertTrue(job.start(now: Date(timeIntervalSince1970: 1_700_000_010)))
        _ = job.beginNextEntry()
        job.markDone(itemID: "1")
        XCTAssertTrue(job.pause())

        let data = try JSONEncoder().encode(job)
        let restored = try JSONDecoder().decode(VaultJob.self, from: data)
        XCTAssertEqual(restored, job)
        XCTAssertEqual(restored.nextPendingEntry?.id, "2")
    }

    func testDragSelectionResolverUsesBaseAndIntersection() {
        let frames = [
            BrowserItemFrame(
                itemID: "a",
                rect: BrowserSelectionRect(x: 0, y: 0, width: 50, height: 50)
            ),
            BrowserItemFrame(
                itemID: "b",
                rect: BrowserSelectionRect(x: 60, y: 0, width: 50, height: 50)
            ),
            BrowserItemFrame(
                itemID: "c",
                rect: BrowserSelectionRect(x: 0, y: 100, width: 50, height: 50)
            ),
        ]
        // 오른쪽 아래에서 왼쪽 위로 끌어도 같은 사각형입니다.
        let rect = BrowserSelectionRect(from: 80, 40, to: 10, 10)
        XCTAssertEqual(rect, BrowserSelectionRect(x: 10, y: 10, width: 70, height: 30))
        let selected = DragSelectionResolver.selectedIDs(
            frames: frames,
            dragRect: rect,
            baseSelectedIDs: ["c"]
        )
        XCTAssertEqual(selected, ["a", "b", "c"])

        var selection = BrowserSelection(isSelectionMode: true)
        selection.replaceSelection(with: selected)
        XCTAssertEqual(selection.count, 3)
    }

    func testSummaryDeduplicatesNestedSelectionAndDistribution() {
        let folder = item("f", "폴더", directory: true)
        let photo = item("a", "사진.jpg", size: 100, path: "/폴더/사진.jpg")
        let photo2 = item("b", "사진2.jpg", size: 200, path: "/폴더/사진2.jpg")
        let asOf = Date(timeIntervalSince1970: 1_700_000_000)
        // 폴더와 그 안의 사진을 함께 골라도 사진은 한 번만 셉니다.
        let summary = BrowserSelectionSummary.summarize(
            selected: [folder, photo],
            descendants: [photo, photo2],
            indexAsOf: asOf
        )
        XCTAssertEqual(summary.selectedItemCount, 2)
        XCTAssertEqual(summary.fileCount, 2)
        XCTAssertEqual(summary.folderCount, 1)
        XCTAssertEqual(summary.totalBytes, 300)
        XCTAssertEqual(summary.indexAsOf, asOf)
        XCTAssertEqual(summary.kindDistribution.first?.kind, .image)
        XCTAssertEqual(summary.kindDistribution.first?.count, 2)
    }

    func testRecentDownloadRecordCanOpen() {
        let displayOnly = RecentDownloadRecord(
            itemID: "1",
            locationDisplay: "파일 앱 > 다운로드"
        )
        XCTAssertFalse(displayOnly.canOpen)
        let openable = RecentDownloadRecord(
            itemID: "1",
            locationDisplay: "파일 앱 > 다운로드",
            localPath: "/tmp/다운로드/파일.txt"
        )
        XCTAssertTrue(openable.canOpen)
    }
}
