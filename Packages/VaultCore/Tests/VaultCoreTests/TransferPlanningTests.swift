import Foundation
import VaultCore
import XCTest

final class TransferCompareTests: XCTestCase {
    private func descriptor(
        size: Int64 = 100,
        modifiedAt: Date? = nil,
        md5: String? = nil
    ) -> TransferFileDescriptor {
        TransferFileDescriptor(name: "a.txt", size: size, modifiedAt: modifiedAt, md5Checksum: md5)
    }

    func testCompareRules() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        XCTAssertEqual(
            TransferCompare.compare(source: descriptor(size: 1), target: descriptor(size: 2)),
            .different
        )
        XCTAssertEqual(
            TransferCompare.compare(source: descriptor(md5: "ABC"), target: descriptor(md5: "abc")),
            .identical
        )
        XCTAssertEqual(
            TransferCompare.compare(
                source: descriptor(modifiedAt: early, md5: "aaa"),
                target: descriptor(modifiedAt: late, md5: "bbb")
            ),
            .different
        )
        XCTAssertEqual(
            TransferCompare.compare(source: descriptor(modifiedAt: early), target: descriptor(modifiedAt: late)),
            .dateOnlyDifferent
        )
        XCTAssertEqual(
            TransferCompare.compare(
                source: descriptor(modifiedAt: early, md5: "aaa"),
                target: descriptor(modifiedAt: late)
            ),
            .dateOnlyDifferent
        )
        XCTAssertEqual(
            TransferCompare.compare(source: descriptor(modifiedAt: early), target: descriptor(modifiedAt: early)),
            .identical
        )
        XCTAssertEqual(TransferCompare.compare(source: descriptor(), target: descriptor()), .identical)
    }
}

final class TransferPlannerTests: XCTestCase {
    private func file(
        _ path: String,
        size: Int64 = 100,
        modifiedAt: Date? = nil,
        md5: String? = nil
    ) -> TransferFileDescriptor {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return TransferFileDescriptor(
            name: name,
            relativePath: path,
            size: size,
            modifiedAt: modifiedAt,
            md5Checksum: md5
        )
    }

    func testPlanTransfersNewAndSkipsIdentical() {
        let source = [file("새 파일.txt"), file("같은 파일.txt", md5: "aaa")]
        let target = [file("같은 파일.txt", md5: "aaa")]
        let plan = TransferPlanner.plan(
            source: source,
            target: target,
            conflictPolicy: nil,
            dateOnlyPolicy: .ask
        )
        XCTAssertEqual(plan.map(\.action), [
            .transfer(destinationName: "새 파일.txt"),
            .skip(reason: "이미 같은 파일이 있어 건너뜁니다."),
        ])
    }

    func testPlanConflictPolicies() {
        let source = [file("보고서.txt", size: 200)]
        let target = [file("보고서.txt", size: 100), file("보고서 (1).txt", size: 50)]
        let ask = TransferPlanner.plan(source: source, target: target, conflictPolicy: nil, dateOnlyPolicy: .ask)
        XCTAssertEqual(ask.first?.action, .askConflict)
        let skip = TransferPlanner.plan(source: source, target: target, conflictPolicy: .skip, dateOnlyPolicy: .ask)
        XCTAssertEqual(skip.first?.action, .skip(reason: "같은 이름의 파일이 있어 건너뜁니다."))
        let replace = TransferPlanner.plan(
            source: source,
            target: target,
            conflictPolicy: .replace,
            dateOnlyPolicy: .ask
        )
        XCTAssertEqual(replace.first?.action, .transfer(destinationName: "보고서.txt"))
        let keepBoth = TransferPlanner.plan(
            source: source,
            target: target,
            conflictPolicy: .keepBoth,
            dateOnlyPolicy: .ask
        )
        XCTAssertEqual(keepBoth.first?.action, .transfer(destinationName: "보고서 (2).txt"))
    }

    func testPlanDateOnlyPolicies() {
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)
        let source = [file("a.txt", modifiedAt: late)]
        let target = [file("a.txt", modifiedAt: early)]
        let ask = TransferPlanner.plan(source: source, target: target, conflictPolicy: nil, dateOnlyPolicy: .ask)
        XCTAssertEqual(ask.first?.action, .askDateOnly)
        let same = TransferPlanner.plan(source: source, target: target, conflictPolicy: nil, dateOnlyPolicy: .same)
        XCTAssertEqual(same.first?.action, .skip(reason: "수정일만 달라 같은 파일로 보고 건너뜁니다."))
        // MD5가 없으면 내용 비교 정책이어도 물어야 합니다.
        let compare = TransferPlanner.plan(
            source: source,
            target: target,
            conflictPolicy: nil,
            dateOnlyPolicy: .compare
        )
        XCTAssertEqual(compare.first?.action, .askDateOnly)
    }

    func testPlanKeepsEmptyFoldersAndMatchesPathsCaseInsensitively() {
        let folder = TransferFileDescriptor(name: "빈 폴더", relativePath: "빈 폴더", isDirectory: true)
        let nested = file("폴더/Report.TXT", size: 200)
        let target = [file("폴더/report.txt", size: 100)]
        let plan = TransferPlanner.plan(
            source: [folder, nested],
            target: target,
            conflictPolicy: .replace,
            dateOnlyPolicy: .ask
        )
        XCTAssertEqual(plan.map(\.action), [
            .createFolder,
            .transfer(destinationName: "Report.TXT"),
        ])
    }

    func testFlattenRecursesAndNormalizesNFC() {
        let decomposed = "한글 폴더".decomposedStringWithCanonicalMapping
        let tree = [
            TransferSourceNode(name: decomposed, isDirectory: true, children: [
                TransferSourceNode(name: "문서.txt", size: 10),
                TransferSourceNode(name: "빈 폴더", isDirectory: true),
            ]),
            TransferSourceNode(name: "루트.txt", size: 5),
        ]
        let flattened = TransferTreeFlattener.flatten(tree)
        XCTAssertEqual(flattened.map(\.relativePath), [
            "한글 폴더",
            "한글 폴더/문서.txt",
            "한글 폴더/빈 폴더",
            "루트.txt",
        ])
        XCTAssertEqual(flattened.map(\.isDirectory), [true, false, true, false])
        XCTAssertEqual(flattened[1].size, 10)
    }
}

final class TransferSettingsTests: XCTestCase {
    func testRememberUploadPlace() {
        var settings = TransferSettings(rememberUploadPlace: true)
        settings.recordUploadFolder(path: "/보관함/사진")
        XCTAssertEqual(settings.lastUploadFolderPath, "/보관함/사진")

        var forgetting = TransferSettings(rememberUploadPlace: false)
        forgetting.recordUploadFolder(path: "/보관함/사진")
        XCTAssertNil(forgetting.lastUploadFolderPath)
    }

    func testMegabytesPerSecondConversion() {
        var settings = TransferSettings()
        XCTAssertNil(settings.uploadLimitBytesPerSecond)
        settings.uploadLimitMegabytesPerSecond = 2.5
        settings.downloadLimitMegabytesPerSecond = 0
        XCTAssertEqual(settings.uploadLimitBytesPerSecond, 2_621_440)
        XCTAssertNil(settings.downloadLimitBytesPerSecond)
        settings.downloadLimitMegabytesPerSecond = -1
        XCTAssertNil(settings.downloadLimitBytesPerSecond)
    }
}
