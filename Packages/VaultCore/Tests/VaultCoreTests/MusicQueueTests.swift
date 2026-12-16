import VaultCore
import XCTest

final class MusicQueueTests: XCTestCase {
    func testStopsAtEndsWithoutRepeat() {
        var queue = MusicQueue(ids: ["a", "b"], currentID: "a")
        XCTAssertFalse(queue.goBack())
        XCTAssertTrue(queue.advance(automatic: true))
        XCTAssertEqual(queue.currentID, "b")
        XCTAssertFalse(queue.advance(automatic: true))
        XCTAssertEqual(queue.currentID, "b")
    }

    func testRepeatAllWrapsAround() {
        var queue = MusicQueue(ids: ["a", "b"], currentID: "b")
        queue.repeatMode = .all
        XCTAssertTrue(queue.advance(automatic: true))
        XCTAssertEqual(queue.currentID, "a")
        XCTAssertTrue(queue.goBack())
        XCTAssertEqual(queue.currentID, "b")
    }

    func testRepeatOneKeepsSongOnlyWhenItEnds() {
        var queue = MusicQueue(ids: ["a", "b"], currentID: "a")
        queue.repeatMode = .one
        XCTAssertTrue(queue.advance(automatic: true))
        XCTAssertEqual(queue.currentID, "a")
        XCTAssertTrue(queue.advance(automatic: false))
        XCTAssertEqual(queue.currentID, "b")
    }

    func testShuffleKeepsCurrentSongAndPlaysEachOnce() {
        let ids = (0 ..< 20).map(String.init)
        var queue = MusicQueue(ids: ids, currentID: "7")
        queue.setShuffled(true)
        XCTAssertEqual(queue.currentID, "7")
        var played = ["7"]
        while queue.advance(automatic: true) {
            played.append(queue.currentID)
        }
        XCTAssertEqual(played.count, ids.count)
        XCTAssertEqual(Set(played), Set(ids))

        queue.setShuffled(false)
        while queue.goBack() {}
        XCTAssertEqual(queue.currentID, "0")
    }

    func testUnknownSongPlaysAlone() {
        var queue = MusicQueue(ids: ["a"], currentID: "z")
        XCTAssertEqual(queue.currentID, "z")
        XCTAssertFalse(queue.advance(automatic: false))
    }
}
