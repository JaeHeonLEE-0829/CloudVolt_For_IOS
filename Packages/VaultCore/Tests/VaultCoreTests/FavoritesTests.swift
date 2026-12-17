import Foundation
import VaultCore
import XCTest

final class FavoritesTests: XCTestCase {
    func testFavoriteFolderOptionsSkipMovingSubtree() throws {
        var engine = FavoritesEngine()
        try engine.createFolder(id: "a", name: "여행")
        try engine.createFolder(id: "b", name: "2026", parentID: "a")
        try engine.createFolder(id: "c", name: "가족")
        XCTAssertEqual(engine.folderOptions().map(\.id), ["c", "a", "b"])
        XCTAssertEqual(engine.folderOptions().map(\.depth), [1, 1, 2])
        XCTAssertEqual(engine.folderOptions(moving: ["a"]).map(\.id), ["c"])
        XCTAssertEqual(engine.trailText(ofFolder: "b"), "여행 › 2026")
    }

    func testRefreshPathsFollowsVaultMoves() throws {
        var engine = FavoritesEngine()
        try engine.addItem(itemID: "p", itemPath: "/a.jpg", isDirectory: false)
        let moved = VaultBrowserItem(id: "p", name: "b.jpg", isDirectory: false, path: "/사진/b.jpg")
        XCTAssertTrue(engine.refreshPaths(from: ["p": moved]))
        XCTAssertEqual(engine.document.items.first?.itemPath, "/사진/b.jpg")
        XCTAssertFalse(engine.refreshPaths(from: ["p": moved]))
    }

    func testIndexLookupAnswersOnlyWhenBuilt() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        let unknown = try await index.items(ids: ["p"])
        XCTAssertNil(unknown)
        let item = VaultBrowserItem(id: "p", name: "a.jpg", isDirectory: false, path: "/a.jpg")
        try await index.rebuild(items: [item])
        let found = try await index.items(ids: ["p", "gone"])
        XCTAssertEqual(found?.map(\.id), ["p"])
    }
}
