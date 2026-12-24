import DriveClient
import Foundation
import VaultCore
import VaultCrypto
import XCTest

/// 휴지통을 나눠 읽는 동작을 시험합니다. 이름은 풀 수 없는 값이라 암호화 시간이 들지 않습니다.
final class TrashListingTests: XCTestCase {
    private static let crypt = VaultCrypt(password: "dummy-password", password2: "")
    private let start = Date(timeIntervalSince1970: 1_600_000_000)

    private func makeFile(
        _ id: String,
        parent: String = "root",
        folder: Bool = false,
        explicit: Bool = true,
        trashed: Bool = true,
        modified: TimeInterval = 0
    ) -> DriveFile {
        DriveFile(
            id: id,
            name: "broken",
            mimeType: folder ? DriveFile.folderMimeType : "application/octet-stream",
            modifiedTime: start.addingTimeInterval(modified),
            parents: [parent],
            trashed: trashed,
            explicitlyTrashed: explicit
        )
    }

    private func makeEngine(_ service: MockTrashService) -> VaultTrashEngine {
        VaultTrashEngine(service: service, crypt: Self.crypt, vaultRootID: "root")
    }

    /// 조각을 몇 번 나눠도 앞뒤가 정확히 이어지고, 바깥쪽은 끝이 없습니다.
    func testSlicesHaveNoGapOrOverlap() {
        let now = Date(timeIntervalSince1970: 1_800_000_000.7)
        var slices = [DriveListSlice(.trashedFiles)]
        for _ in 0 ..< 4 {
            slices = slices.flatMap { $0.split(now: now) }
            XCTAssertNil(slices.first?.to)
            XCTAssertNil(slices.last?.from)
            for (newer, older) in zip(slices, slices.dropFirst()) {
                XCTAssertNotNil(newer.from)
                XCTAssertEqual(newer.from, older.to)
            }
        }
        XCTAssertEqual(slices.count, 256)
        let narrow = DriveListSlice(.trashedFiles, from: now, to: now.addingTimeInterval(30))
        XCTAssertEqual(narrow.split(now: now), [narrow])
    }

    /// 여러 조각으로 나뉘어도 빠지거나 겹치지 않고 최신순입니다.
    func testSlicedListingHasEveryItemOnceNewestFirst() async throws {
        let service = MockTrashService()
        service.pageSize = 100
        // 한 시기에 몰린 항목과 고르게 퍼진 항목, 경계에 걸리는 정각 시각을 섞습니다.
        service.trashedFiles = (0 ..< 5_000).map {
            makeFile("f\($0)", modified: $0 % 2 == 0 ? Double($0) : Double($0) * 40_000)
        }
        let partials = Partials()
        let listing = try await makeEngine(service).loadListing { await partials.add($0) }
        XCTAssertTrue(listing.isComplete)
        XCTAssertEqual(listing.items.count, 5_000)
        XCTAssertEqual(Set(listing.items.map(\.id)).count, 5_000)
        XCTAssertEqual(listing.readCount, 5_000)
        let times = listing.items.compactMap(\.modifiedAt)
        XCTAssertEqual(times, times.sorted(by: >))
        XCTAssertGreaterThan(Set(service.pageRequests.map { "\($0)" }).count, 4)
        let first = await partials.values.first
        XCTAssertEqual(first?.isComplete, false)
        XCTAssertLessThan(first?.readCount ?? .max, 5_000)
    }

    /// 폴더째 지운 것은 폴더만 보이지만, 표시가 이상해도 부모가 살아 있으면 보입니다.
    func testItemsInsideTrashedFolderAreHidden() async throws {
        let service = MockTrashService()
        service.pageSize = 2
        service.childrenByParent["root"] = [makeFile("live", folder: true, trashed: false)]
        service.trashedFiles = [
            makeFile("inside-1", parent: "sub", explicit: false),
            makeFile("own", parent: "sub", explicit: true),
            makeFile("odd", parent: "live", explicit: false),
            makeFile("odd-root", explicit: false),
            makeFile("inside-2", parent: "folder", explicit: false),
            makeFile("folder", folder: true),
            makeFile("sub", parent: "folder", folder: true, explicit: false),
            makeFile("other-1", parent: "live", folder: true),
            makeFile("other-2", parent: "live", folder: true),
        ]
        let listing = try await makeEngine(service).loadListing()
        XCTAssertEqual(
            Set(listing.items.map(\.id)),
            ["own", "odd", "odd-root", "folder", "other-1", "other-2"]
        )
        XCTAssertEqual(listing.readCount, 9)
        // 폴더를 지우면 안의 항목은 Drive가 함께 지우므로 비우기에서 따로 지우지 않습니다.
        try await makeEngine(service).emptyTrash()
        XCTAssertEqual(Set(service.deletedIDs), ["own", "folder", "other-1", "other-2"])
    }

    /// 살아 있는 폴더는 색인에서 먼저 찾고, 없으면 Drive에 한 번만 묻습니다.
    func testLiveParentsComeFromIndexThenDriveOnce() async throws {
        let service = MockTrashService()
        service.childrenByParent["root"] = [makeFile("known", folder: true, trashed: false)]
        service.trashedFiles = (0 ..< 30).map { makeFile("a\($0)", parent: "indexed") }
            + (0 ..< 30).map { makeFile("b\($0)", parent: "known") }
            + [makeFile("out-1", parent: "gone"), makeFile("out-2", parent: "stray")]
        var engine = makeEngine(service)
        engine.indexedFolders = { ids in
            ids.compactMap { id in
                switch id {
                case "indexed":
                    VaultBrowserItem(id: id, name: "사진", isDirectory: true, parentID: "root", path: "/사진")
                // 다른 보관함의 색인이 남아 있어도 이 보관함으로 이어지지 않으면 제외합니다.
                case "stray":
                    VaultBrowserItem(id: id, name: "딴곳", isDirectory: true, parentID: "other-root", path: "/딴곳")
                default:
                    nil
                }
            }
        }
        let listing = try await engine.loadListing()
        XCTAssertEqual(listing.items.count, 60)
        XCTAssertFalse(listing.items.contains { $0.id.hasPrefix("out") })
        XCTAssertEqual(service.metadataRequests.sorted(), ["gone", "known", "other-root"])

        // 지우기 전에는 색인을 믿지 않습니다. Drive에 없는 폴더라 보관함 밖으로 봅니다.
        let item = try XCTUnwrap(listing.items.first { $0.id == "a0" })
        let result = await engine.deletePermanently(items: [item])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(service.deletedIDs.isEmpty)
    }

    /// 모르는 폴더가 많으면 하나씩 묻지 않고 폴더 목록으로 알아냅니다.
    func testManyUnknownParentsAreReadAsList() async throws {
        let service = MockTrashService()
        service.childrenByParent["root"] = (0 ..< 1_500).map {
            makeFile("d\($0)", folder: true, trashed: false, modified: Double($0) * 1_000)
        }
        service.trashedFiles = (0 ..< 1_500).map { makeFile("f\($0)", parent: "d\($0)") }
        let listing = try await makeEngine(service).loadListing()
        XCTAssertEqual(listing.items.count, 1_500)
        XCTAssertLessThan(service.metadataRequests.count, 50)
    }

    /// 한 조각이 실패해도 나머지는 보여 주고, 비우기는 아무것도 지우지 않습니다.
    func testPartialFailureKeepsRestAndBlocksEmptying() async throws {
        let service = MockTrashService()
        service.pageSize = 50
        service.trashedFiles = (0 ..< 1_000).map { makeFile("f\($0)", modified: Double($0) * 200_000) }
        service.pageError = { $0.from == nil && $0.to != nil ? .serverError(statusCode: 500, retryAfterSeconds: nil) : nil }
        let listing = try await makeEngine(service).loadListing()
        XCTAssertFalse(listing.isComplete)
        XCTAssertGreaterThan(listing.items.count, 50)
        XCTAssertLessThan(listing.items.count, 1_000)
        do {
            try await makeEngine(service).emptyTrash()
            XCTFail("다 읽지 못했으면 비우지 않아야 합니다")
        } catch {
            XCTAssertEqual(error as? DriveError, .serverError(statusCode: 500, retryAfterSeconds: nil))
        }
        XCTAssertTrue(service.deletedIDs.isEmpty)

        // 요청이 막히면 새 요청을 더 보내지 않습니다.
        let before = service.pageRequests.count
        service.pageError = { _ in .rateLimited(retryAfterSeconds: nil) }
        do {
            _ = try await makeEngine(service).loadListing()
            XCTFail("하나도 못 읽었으면 오류를 던져야 합니다")
        } catch {
            XCTAssertEqual(error as? DriveError, .rateLimited(retryAfterSeconds: nil))
        }
        XCTAssertLessThanOrEqual(service.pageRequests.count - before, 2)
    }

    func testCancellingStopsReading() async throws {
        let service = MockTrashService()
        service.pageSize = 10
        service.pageDelay = .milliseconds(20)
        service.trashedFiles = (0 ..< 5_000).map { makeFile("f\($0)", modified: Double($0) * 1_000) }
        let engine = makeEngine(service)
        let task = Task { try await engine.loadListing() }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        let count = service.pageRequests.count
        XCTAssertLessThan(count, 100)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(service.pageRequests.count, count)
    }

    func testEmptyingReportsProgress() async throws {
        let service = MockTrashService()
        service.trashedFiles = (0 ..< 5).map { makeFile("f\($0)") }
        let log = ProgressLog()
        try await makeEngine(service).emptyTrash { await log.add($0) }
        let values = await log.values
        XCTAssertEqual(values.first, .reading(count: 0))
        XCTAssertEqual(values.suffix(6), (0 ... 5).map { .deleting(done: $0, total: 5) }[...])
    }
}

private actor Partials {
    private(set) var values: [VaultTrashListing] = []

    func add(_ listing: VaultTrashListing) {
        values.append(listing)
    }
}

private actor ProgressLog {
    private(set) var values: [TrashProgress] = []

    func add(_ progress: TrashProgress) {
        values.append(progress)
    }
}
