import Foundation
import VaultCore
import XCTest

final class SharedLinkTests: XCTestCase {
    private struct Case {
        var link: String
        var mime: String?
        var preferred: String?
        var suggested: String?
        var expected: String?

        init(_ link: String, _ mime: String?, _ preferred: String?, suggested: String? = nil, _ expected: String?) {
            self.link = link
            self.mime = mime
            self.preferred = preferred
            self.suggested = suggested
            self.expected = expected
        }
    }

    private func check(_ cases: [Case], line: UInt = #line) throws {
        for item in cases {
            let url = try XCTUnwrap(URL(string: item.link), item.link, line: line)
            let name = SharedLink.fileName(
                mimeType: item.mime,
                statusCode: url.scheme == "data" ? nil : 200,
                suggestedName: item.suggested,
                url: url,
                preferredExtension: item.preferred
            )
            XCTAssertEqual(name, item.expected, item.link, line: line)
        }
    }

    func testDownloadURL() throws {
        let cases: [(String, String?)] = [
            ("https://a.com/b.jpg?x=1&y=%2F", "https://a.com/b.jpg?x=1&y=%2F"),
            ("http://a.com/%ED%95%9C.jpg", "https://a.com/%ED%95%9C.jpg"),
            ("HTTP://a.com:80/b", "https://a.com/b"),
            ("https://a.com:8443/b", "https://a.com:8443/b"),
            ("data:image/png;base64,iVBORw0KGgo=", "data:image/png;base64,iVBORw0KGgo="),
            ("file:///etc/passwd", nil),
            ("javascript:alert(1)", nil),
            ("blob:https://a.com/1234", nil),
            ("ftp://a.com/b", nil),
            ("https://user:pw@a.com/b", nil),
            ("https://user@a.com/b", nil),
            ("https:///b.jpg", nil),
            ("https:b.jpg", nil),
            ("b.jpg", nil),
        ]
        for (link, expected) in cases {
            let url = try XCTUnwrap(URL(string: link), link)
            XCTAssertEqual(SharedLink.downloadURL(for: url)?.absoluteString, expected, link)
        }
    }

    func testImageCDNNames() throws {
        let wikimedia = "https://upload.wikimedia.org/wikipedia/commons/a/ab/"
            + String(repeating: "%EA%B2%BD%EB%B3%B5%EA%B6%81_", count: 20) + ".jpg"
        try check([
            Case("https://pbs.twimg.com/media/GabcXYZ?format=jpg&name=large", "image/jpeg", "jpeg", "GabcXYZ.jpeg"),
            Case("https://pbs.twimg.com/media/GabcXYZ.jpg:large", "image/jpeg", "jpeg", "GabcXYZ.jpg"),
            Case("https://i.pinimg.com/originals/aa/bb/aabbcc.jpg", "image/jpeg", "jpeg", "aabbcc.jpg"),
            Case("https://postfiles.pstatic.net/M/IMG_1234.JPG?type=w966", "image/jpeg", "jpeg", "IMG_1234.JPG"),
            Case("https://image.dcinside.com/viewimage.php?id=1&no=2", "image/png", "png", "viewimage.png"),
            Case(
                "https://image.dcinside.com/viewimage.php?id=1", "image/gif", "gif",
                suggested: "움짤.gif", "움짤.gif"
            ),
            Case("https://encrypted-tbn0.gstatic.com/images?q=tbn:ANd9GcQ&s", "image/jpeg", "jpeg", "images.jpeg"),
            Case("https://i0.hdslb.com/bfs/photo.jpg@webp", "image/webp", "webp", "photo.webp"),
            Case("https://a.com/photo.png", "image/webp; charset=binary", "webp", "photo.webp"),
            Case("https://a.com/Hello.World", "image/png", "png", "Hello.World.png"),
            Case("https://a.com/raw.dng", "image/tiff", "tiff", "raw.dng"),
            Case("https://a.com/icon.svg", "image/svg+xml", "svg", "icon.svg"),
            Case("https://a.com/watch/", "video/mp4", "mp4", "watch.mp4"),
            Case("https://a.com/song.mp4", "audio/mp4", "m4a", "song.m4a"),
            Case("https://a.com/", "image/png", "png", suggested: "unknown", "공유한 파일.png"),
            Case("https://a.com/x.png", "image/png", "png", suggested: "Unknown.png", "x.png"),
            Case("data:image/png;base64,iVBO/abc", "image/png", "png", suggested: "abc", "공유한 파일.png"),
            Case(
                wikimedia, "image/jpeg", "jpeg",
                String(String(repeating: "경복궁_", count: 20).prefix(55)) + ".jpg"
            ),
        ])
    }

    func testOtherFilesKeepTheirExtension() throws {
        try check([
            Case("https://a.com/files/model.blend", "application/octet-stream", nil, "model.blend"),
            Case("https://a.com/files/a.hwp?dl=1", "application/octet-stream", nil, suggested: "보고서", "보고서.hwp"),
            Case("https://a.com/down.php", "application/octet-stream", nil, suggested: "보고서", "보고서"),
            Case("https://a.com/down.do", "application/pdf", "pdf", "down.pdf"),
            Case("https://arxiv.org/pdf/2401.12345v2", "application/pdf", "pdf", "2401.12345v2.pdf"),
            Case("https://a.com/book.ipynb", "application/json", "json", "book.ipynb"),
            Case("https://a.com/..%2F..%2Fetc%2Fpasswd", "application/octet-stream", nil, ".._.._etc_passwd"),
            Case("https://a.com/%ZZ.zip", "application/zip", "zip", "%ZZ.zip"),
        ])
    }

    func testPagesAndFailuresAreNotFiles() throws {
        try check([
            Case("https://a.com/a.jpg", "text/html; charset=utf-8", "html", nil),
            Case("https://a.com/a.jpg", "Application/XHTML+XML", nil, nil),
            Case("https://a.com/a.jpg", nil, nil, nil),
            Case("https://a.com/a.jpg", " ", nil, nil),
        ])
        let url = try XCTUnwrap(URL(string: "https://a.com/a.jpg"))
        for status in [0, 204, 206, 304, 403, 404, 500] {
            XCTAssertNil(SharedLink.fileName(
                mimeType: "image/jpeg", statusCode: status, suggestedName: nil, url: url, preferredExtension: "jpg"
            ))
        }
    }

    func testSanitizedNames() {
        func check(_ name: String, _ preferred: String?, _ expected: String) {
            let result = SharedLink.sanitizedFileName(name, preferredExtension: preferred)
            XCTAssertEqual(Array(result.unicodeScalars), Array(expected.unicodeScalars), expected)
            assertInvariants(name, preferred)
        }
        check("", nil, "공유한 파일")
        check("..", "jpg", "공유한 파일.jpg")
        check(" . . ", nil, "공유한 파일")
        check("  사진.png. ", "jpg", "사진.png")
        check("a/b\\c:d*e?.txt", nil, "a_b_c_d_e_.txt")
        check("a\u{0}b\r\nc\u{7F}\u{85}\u{2028}.txt", nil, "a_b__c___.txt")
        check("사진\u{202E}gpj.exe", nil, "사진gpj.exe")
        check("\u{1112}\u{1161}\u{11AB}.txt", nil, "\u{D55C}.txt")
        check("👨‍👩‍👧.png", nil, "👨‍👩‍👧.png")
        check("CON", nil, "_CON")
        check("con.tar.gz", nil, "_con.tar.gz")
        check("nul .txt", nil, "_nul .txt")
        check("con" + String(repeating: " ", count: 200) + "x.txt", nil, "_con.txt")
        check("무제", ".PNG", "무제.png")
        check("무제", "../x", "무제")
        check(String(repeating: "a", count: 10_000) + ".jpeg", "png", String(repeating: "a", count: 138) + ".jpeg")
        check("e" + String(repeating: "\u{301}", count: 10_000), "txt", "공유한 파일.txt")
    }

    func testRandomNamesKeepInvariants() throws {
        let pieces = [
            "a", "Z", "7", ".", ".", " ", "/", "\\", ":", "*", "?", "\"", "<", ">", "|", "%", "%2F", "_", "..", "con", "NUL.",
            ".jpg", ".php", "@webp", ":large", "한글", "\u{1112}", "\u{1161}", "\u{11AB}", "e\u{301}", "\u{338}", "👨‍👩‍👧", "🇰🇷",
            "\u{202E}", "\u{200B}", "\u{200D}", "\u{FEFF}", "\u{0}", "\r\n", "\t", "\u{2028}", "\u{3000}", "\u{A0}", "\u{FFFF}",
        ]
        let extensions: [String?] = [nil, "", "jpg", ".PNG", "webp", "264", "../x", "a b"]
        let mimes = ["image/jpeg", "image/webp", "video/mp4", "audio/mpeg", "application/octet-stream", "application/pdf"]
        let url = try XCTUnwrap(URL(string: "https://a.com/..%2Fviewimage.php"))
        for _ in 0 ..< 5_000 {
            var name = ""
            for _ in 0 ..< Int.random(in: 0 ... 60) {
                if Int.random(in: 0 ..< 4) == 0, let scalar = Unicode.Scalar(UInt32.random(in: 0 ... 0x10FFFF)) {
                    name.unicodeScalars.append(scalar)
                } else {
                    name += pieces.randomElement() ?? ""
                }
            }
            let preferred = extensions.randomElement() ?? nil
            assertInvariants(name, preferred)
            let shared = SharedLink.fileName(
                mimeType: mimes.randomElement(), statusCode: 200, suggestedName: name, url: url, preferredExtension: preferred
            )
            try assertInvariants(XCTUnwrap(shared), preferred, unchanged: true)
        }
    }

    private func assertInvariants(_ name: String, _ preferred: String?, unchanged: Bool = false, line: UInt = #line) {
        let result = SharedLink.sanitizedFileName(name, preferredExtension: preferred)
        func detail() -> String {
            name.unicodeScalars.prefix(300).map { String($0.value, radix: 16) }.joined(separator: " ")
        }
        if unchanged {
            XCTAssertEqual(Array(result.utf8), Array(name.utf8), detail(), line: line)
        }
        XCTAssertFalse(result.isEmpty, detail(), line: line)
        XCTAssertLessThanOrEqual(result.utf8.count, 143, detail(), line: line)
        XCTAssertFalse(result.unicodeScalars.contains {
            $0.value < 0x20 || VaultNameValidator.forbiddenCharacters.contains(Character($0))
        }, detail(), line: line)
        XCTAssertEqual(
            Array(SharedLink.sanitizedFileName(result, preferredExtension: preferred).utf8), Array(result.utf8), detail(), line: line
        )
        // 보관함의 이름 검사도 그대로 통과해야 합니다.
        XCTAssertEqual(try? VaultNameValidator.validatedName(result), result, detail(), line: line)
    }
}
