import DriveClient
import Foundation
import VaultCore
import XCTest

private struct Interrupted: Error {}

final class VaultIndexSynchronizerTests: XCTestCase {
    /// 폴더 ID별 항목을 돌려주는 가짜 Drive입니다.
    private actor FakeDrive: VaultIndexSource {
        var folders: [String: [VaultBrowserItem]]
        var pages: [VaultIndexChangePage] = []
        var failsAfterReads: Int?
        var expiresToken = false
        private(set) var readFolderIDs: [String] = []

        init(_ folders: [String: [VaultBrowserItem]]) {
            self.folders = folders
        }

        func rootFolderID() -> String {
            "root"
        }

        func startChangesToken() -> String {
            "start"
        }

        func contents(of requested: [NameIndexFolder]) throws -> [VaultBrowserItem] {
            if let left = failsAfterReads {
                guard left > 0 else {
                    throw Interrupted()
                }
                failsAfterReads = left - 1
            }
            readFolderIDs += requested.map(\.id)
            return requested.flatMap { folder in
                (folders[folder.id] ?? []).map { item in
                    var item = item
                    item.parentID = folder.id
                    item.path = VaultPath.appending(item.name, to: folder.path)
                    return item
                }
            }
        }

        func changes(after token: String) throws -> VaultIndexChangePage {
            if expiresToken, token != "start" {
                throw DriveError.unexpectedStatus(statusCode: 410)
            }
            guard !pages.isEmpty else {
                return VaultIndexChangePage(changes: [], nextToken: token + "'", hasMore: false)
            }
            return pages.removeFirst()
        }

        func set(_ id: String, _ items: [VaultBrowserItem]) {
            folders[id] = items
        }

        func setPages(_ pages: [VaultIndexChangePage]) {
            self.pages = pages
        }

        func setFailure(afterReads: Int?) {
            failsAfterReads = afterReads
        }

        func expire() {
            expiresToken = true
        }

        func resetReads() {
            readFolderIDs = []
        }
    }

    private static func item(_ id: String, _ name: String, directory: Bool = false, parent: String? = nil) -> VaultBrowserItem {
        VaultBrowserItem(id: id, name: name, isDirectory: directory, size: 1, parentID: parent, path: "/" + name)
    }

    private func sampleDrive() -> FakeDrive {
        FakeDrive([
            "root": [Self.item("photos", "사진", directory: true), Self.item("memo", "메모.txt")],
            "photos": [Self.item("trip", "여행", directory: true), Self.item("cat", "고양이.jpg")],
            "trip": [Self.item("sea", "바다.jpg")],
        ])
    }

    private func synchronizer(_ index: VaultNameIndex, _ drive: FakeDrive) -> VaultIndexSynchronizer {
        VaultIndexSynchronizer(index: index) { drive }
    }

    private func paths(_ index: VaultNameIndex) async throws -> [String] {
        try await index.descendants(ofFolderPath: "/").map(\.path).sorted()
    }

    func testBuildsOnceThenOnlyReadsChanges() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        let drive = sampleDrive()
        let sync = synchronizer(index, drive)
        try await sync.sync()
        var found = try await paths(index)
        XCTAssertEqual(found, ["/메모.txt", "/사진", "/사진/고양이.jpg", "/사진/여행", "/사진/여행/바다.jpg"].sorted())
        let status = await index.status
        XCTAssertEqual(status, .ready)

        await drive.resetReads()
        // 폴더 이름 변경, 파일 이동, 삭제, 안이 채워진 새 폴더가 한꺼번에 옵니다.
        await drive.set("new", [Self.item("inside", "안.txt")])
        await drive.setPages([
            VaultIndexChangePage(
                changes: [
                    .updated(Self.item("photos", "앨범", directory: true, parent: "root")),
                    .updated(Self.item("memo", "메모.txt", parent: "trip")),
                ],
                nextToken: "t1",
                hasMore: true
            ),
            VaultIndexChangePage(
                changes: [
                    .updated(Self.item("inside", "안.txt", parent: "new")),
                    .updated(Self.item("new", "새 폴더", directory: true, parent: "photos")),
                    .removed(itemID: "cat"),
                ],
                nextToken: "t2",
                hasMore: false
            ),
        ])
        try await sync.sync()
        found = try await paths(index)
        XCTAssertEqual(found, [
            "/앨범", "/앨범/새 폴더", "/앨범/새 폴더/안.txt",
            "/앨범/여행", "/앨범/여행/메모.txt", "/앨범/여행/바다.jpg",
        ].sorted())
        let reads = await drive.readFolderIDs
        XCTAssertEqual(reads, ["new"], "이미 아는 폴더는 다시 읽지 않습니다")
        let token = await index.changesToken
        XCTAssertEqual(token, "t2")
        let hits = try await index.search(query: "바다", scope: .folder(path: "/앨범/여행"))
        XCTAssertEqual(hits.map(\.item.id), ["sea"])
        let deleted = try await index.search(query: "고양이")
        XCTAssertTrue(deleted.isEmpty)
        let children = try await index.children(ofFolderPath: "/앨범/여행", limit: 10)
        XCTAssertEqual(Set(children.map(\.id)), ["memo", "sea"])
    }

    func testRemovingFolderRemovesEverythingInside() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        let drive = sampleDrive()
        let sync = synchronizer(index, drive)
        try await sync.sync()
        // 보관함 밖으로 옮긴 폴더도 같은 결과여야 합니다.
        await drive.setPages([VaultIndexChangePage(
            changes: [.updated(Self.item("photos", "사진", directory: true, parent: "outside"))],
            nextToken: "t1",
            hasMore: false
        )])
        try await sync.sync()
        let found = try await paths(index)
        XCTAssertEqual(found, ["/메모.txt"])
    }

    func testInterruptedBuildResumesAfterReopening() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloudvault-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("index.sqlite")
        let drive = sampleDrive()
        await drive.setFailure(afterReads: 1)
        do {
            let index = try VaultNameIndex(databaseURL: url)
            do {
                try await synchronizer(index, drive).sync()
                XCTFail("중단돼야 합니다")
            } catch is Interrupted {}
            let partial = try await index.search(query: "메모")
            XCTAssertEqual(partial.map(\.item.id), ["memo"], "만드는 중에도 모은 이름은 찾습니다")
        }
        await drive.setFailure(afterReads: nil)
        let reopened = try VaultNameIndex(databaseURL: url)
        try await synchronizer(reopened, drive).sync()
        let found = try await paths(reopened)
        XCTAssertEqual(found.count, 5)
        let reads = await drive.readFolderIDs
        XCTAssertEqual(reads, ["root", "photos", "trip"], "읽은 폴더를 다시 읽지 않습니다")
    }

    func testExpiredTokenRebuildsAndClearForgetsNames() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        let drive = sampleDrive()
        let sync = synchronizer(index, drive)
        try await sync.sync()
        await drive.expire()
        await drive.set("trip", [])
        try await sync.sync()
        let found = try await paths(index)
        XCTAssertFalse(found.contains("/사진/여행/바다.jpg"))

        try await index.clear()
        let count = try await index.itemCount()
        XCTAssertEqual(count, 0)
        let canContinue = try await index.canContinue(rootFolderID: "root")
        XCTAssertFalse(canContinue)
    }
}
