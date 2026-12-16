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
