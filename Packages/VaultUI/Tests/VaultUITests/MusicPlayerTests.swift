@testable import VaultUI
import XCTest

final class MusicPlayerTests: XCTestCase {
    func testRepairsKoreanTagsReadAsLatin1() {
        // "가나"의 CP949 바이트(B0 A1 B3 AA)를 Latin-1로 읽은 글자입니다.
        XCTAssertEqual(MusicPlayer.repairedKorean("\u{B0}\u{A1}\u{B3}\u{AA}"), "가나")
    }

    func testKeepsCorrectTags() {
        for text in ["Hello", "가나다", "Caf\u{E9}", "Bj\u{F6}rk"] {
            XCTAssertEqual(MusicPlayer.repairedKorean(text), text)
        }
    }
}
