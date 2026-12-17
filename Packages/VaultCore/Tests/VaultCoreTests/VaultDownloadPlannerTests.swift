import Foundation
import VaultCore
import XCTest

final class VaultDownloadPlannerTests: XCTestCase {
    private let destination = URL(fileURLWithPath: "/tmp/downloads", isDirectory: true)

    private func item(_ path: String, isDirectory: Bool = false, size: Int64 = 10) -> VaultBrowserItem {
        VaultBrowserItem(
            id: "id" + path,
            name: VaultPath.lastComponent(of: path),
            isDirectory: isDirectory,
            size: isDirectory ? 0 : size,
            path: path
        )
    }

    func testFolderKeepsStructureAndSelectedChildIsNotDuplicated() {
        let folder = item("/여행", isDirectory: true)
        let photo = item("/여행/바다/1.jpg")
        let all = [folder, item("/여행/바다", isDirectory: true), photo, item("/여행기.txt")]
        let plan = VaultDownloadPlanner.plan(
            roots: [folder, photo],
            candidates: all,
            destination: destination,
            exists: { _ in false }
        )
        XCTAssertEqual(plan.batch.items.map(\.relativePath), ["여행/바다/1.jpg"])
        XCTAssertEqual(plan.batch.items.first?.sourceReference, photo.id)
        XCTAssertEqual(plan.batch.items.first?.destinationReference, "/tmp/downloads/여행/바다/1.jpg")
        XCTAssertEqual(plan.directories.map(\.path), ["/tmp/downloads/여행", "/tmp/downloads/여행/바다"])
        XCTAssertEqual(plan.totalBytes, 10)
    }

    func testExistingFilesAreNotOverwritten() {
        let taken: Set = ["/tmp/downloads/a.txt", "/tmp/downloads/a (1).txt"]
        let plan = VaultDownloadPlanner.plan(
            roots: [item("/a.txt"), item("/다른/a.txt")],
            candidates: [],
            destination: destination,
            exists: { taken.contains($0) }
        )
        XCTAssertEqual(plan.batch.items.map(\.name), ["a (2).txt", "a (3).txt"])
    }

    func testLocationDisplay() {
        let documents = "/var/mobile/Containers/Data/Application/A/Documents"
        func location(_ path: String) -> [String] {
            let result = VaultDownloadPlanner.location(of: path, documentsPath: documents)
            return [result.display, result.path]
        }
        XCTAssertEqual(location(documents), ["나의 iPhone › CloudVault", ""])
        XCTAssertEqual(location("/private" + documents + "/음악/"), ["나의 iPhone › CloudVault › 음악", "음악"])
        let cloud = "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/받은 파일"
        XCTAssertEqual(location(cloud), ["iCloud Drive › 받은 파일", cloud])
        let local = "/private/var/mobile/Containers/Shared/AppGroup/B/File Provider Storage/Downloads"
        XCTAssertEqual(location(local), ["나의 iPhone › Downloads", local])
        let other = "/private/var/mobile/Containers/Data/Application/C/Documents"
        XCTAssertEqual(location(other), ["Documents", other])
        XCTAssertEqual(
            VaultDownloadPlanner.location(of: local, documentsPath: documents, deviceName: "iPad").display,
            "나의 iPad › Downloads"
        )
    }

    func testOpenPathUsesDownloadedItemAtAppRoot() {
        func batch(_ root: VaultBrowserItem) -> TransferBatch {
            VaultDownloadPlanner.plan(
                roots: [root],
                candidates: [item("/f/a.txt")],
                destination: destination,
                exists: { _ in false }
            ).batch
        }
        var file = batch(item("/b.txt"))
        file.destinationPath = ""
        XCTAssertEqual(VaultDownloadPlanner.openPath(for: file), "b.txt")
        var folder = batch(item("/f", isDirectory: true))
        folder.destinationPath = ""
        XCTAssertEqual(VaultDownloadPlanner.openPath(for: folder), "f")
        folder.destinationPath = "내려받기"
        XCTAssertEqual(VaultDownloadPlanner.openPath(for: folder), "내려받기")
    }

    func testBatchSavedByOlderVersionStillLoads() throws {
        let data = try JSONEncoder().encode(TransferBatch(direction: .download, title: "t"))
        XCTAssertFalse(try XCTUnwrap(String(bytes: data, encoding: .utf8)).contains("destinationDisplay"))
        XCTAssertNil(try JSONDecoder().decode(TransferBatch.self, from: data).destinationDisplay)
    }

    func testUnsafeNamesAreSkipped() {
        let plan = VaultDownloadPlanner.plan(
            roots: [item("/f", isDirectory: true)],
            candidates: [item("/f/../밖.txt"), item("/f/안.txt")],
            destination: destination,
            exists: { _ in false }
        )
        XCTAssertEqual(plan.batch.items.map(\.name), ["안.txt"])
    }
}
