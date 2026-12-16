import Foundation
import VaultCore
import XCTest

private enum SampleError: Error {
    case plain
    case status(Int32, operation: String)
    case labeled(code: Int)
    case named(String)
    case path(path: String, reason: String)
}

private struct DescribedError: Error, CustomStringConvertible {
    let description = "secret-name.txt"
}

/// 진단 리포트에 들어가는 글이 원인은 알려 주고 이름은 흘리지 않는지 확인합니다(이슈 #21, #28).
final class DiagnosticDetailsTests: XCTestCase {
    func testErrorTextKeepsCaseAndNumbersOnly() {
        XCTAssertEqual(ErrorDiagnostics.caseText(SampleError.plain), "plain")
        XCTAssertEqual(ErrorDiagnostics.caseText(SampleError.status(-25_300, operation: "secret")), "status(-25300)")
        XCTAssertEqual(ErrorDiagnostics.caseText(SampleError.labeled(code: 7)), "labeled(7)")
        XCTAssertEqual(ErrorDiagnostics.caseText(SampleError.named("secret-name.txt")), "named")
        XCTAssertEqual(ErrorDiagnostics.caseText(SampleError.path(path: "/사진", reason: "secret")), "path")
        XCTAssertNil(ErrorDiagnostics.caseText(DescribedError()))
        XCTAssertNil(ErrorDiagnostics.caseText(NSError(domain: "secret", code: 1)))
    }

    func testOnlyIdentifiersAndTerminationCodesPass() {
        XCTAssertEqual(ErrorDiagnostics.identifier("invalid_grant"), "invalid_grant")
        XCTAssertNil(ErrorDiagnostics.identifier("휴가 사진"))
        XCTAssertNil(ErrorDiagnostics.identifier("a@b.com"))
        XCTAssertEqual(
            ErrorDiagnostics.terminationCode("Namespace SPRINGBOARD, Code 0x8badf00d /var/mobile/secret.txt"),
            "Namespace SPRINGBOARD, Code 0x8badf00d"
        )
        XCTAssertNil(ErrorDiagnostics.terminationCode("Library not loaded: /var/mobile/secret.txt"))
    }

    func testRepeatedFailuresAreThinnedPerKey() {
        var gate = RepeatedLogGate()
        let logged = (1 ... 10).compactMap { _ in gate.countToLog("list") }
        XCTAssertEqual(logged, [1, 2, 4, 8])
        XCTAssertEqual(gate.countToLog("download"), 1)
    }

    func testPreviousRunStates() {
        XCTAssertTrue(AppRunState.foreground.endedAbnormally)
        XCTAssertTrue(AppRunState.launching.endedAbnormally)
        XCTAssertFalse(AppRunState.background.endedAbnormally)
        XCTAssertFalse(AppRunState.terminated.endedAbnormally)
    }

    func testTransferTextCountsStatesWithoutNames() {
        let states: [TransferItemState] = [.waiting, .failed, .waiting]
        let items = states.map { state in
            TransferItem(batchID: "batch", direction: .upload, name: "secret-name.jpg", state: state)
        }
        let batch = TransferBatch(direction: .upload, title: "secret-title", state: .offline, items: items)
        let text = TransferQueueSnapshot(batches: [batch], isPaused: true).diagnosticText
        XCTAssertEqual(text, "묶음 1개 (오프라인 1), 항목 3개 (대기 중 2, 실패 1), 전체 일시정지")
        XCTAssertEqual(TransferQueueSnapshot().diagnosticText, "묶음 0개, 항목 0개")
    }

    func testIndexTextShowsPhaseCountAndTimeWithoutNames() async throws {
        let index = try VaultNameIndex(databaseURL: nil)
        try await index.beginBuild(rootFolderID: "secret-root", changesToken: "secret-token")
        let folder = VaultBrowserItem(id: "secret-id", name: "secret-name", isDirectory: true, path: "/secret-name")
        try await index.record([folder], contentsOf: [NameIndexFolder(id: "secret-root", path: "/")])
        let building = await index.diagnosticText(isSyncing: true)
        XCTAssertTrue(building.hasPrefix("색인 만드는 중, 지금 맞추는 중, 항목 1개, 읽을 폴더 1개, 마지막 맞춤 없음"), building)
        try await index.finishBuild(asOf: Date(timeIntervalSince1970: 0))
        let ready = await index.diagnosticText(isSyncing: false)
        XCTAssertTrue(ready.contains("마지막 맞춤 1970-01-01T00:00:00Z"), ready)
        XCTAssertFalse((building + ready).contains("secret"))
    }

    func testMaskingHidesPathsURLsClientIDAndRecoveryKit() {
        let kit = """
        비밀번호(password)      : kit pass,word
        보조 비밀번호(password2) : 두번째 값
          2) rclone config create gcrypt crypt password=third password2=fourth --obscure
        """
        let text = """
        \(kit)
        열기 실패 /private/var/mobile/Containers/Data/여행 사진/secret.jpg
        열기 실패 file:///Users/me/secret.jpg
        요청 https://www.googleapis.com/drive/v3/files/secret?q=secret 끝
        로그인 885020979950-abcdefgh12345678abcdefgh12345678.apps.googleusercontent.com
        """
        let masked = DiagnosticReportBuilder().maskedText(text)
        for leaked in ["kit", "word", "두번째", "값", "third", "fourth", "여행", "사진", "secret", "885020979950"] {
            XCTAssertFalse(
                masked.replacingOccurrences(of: "password", with: "").contains(leaked),
                "\(leaked)가 마스킹되지 않았습니다: \(masked)"
            )
        }
        XCTAssertTrue(masked.contains("https://www.googleapis.com/"))
        XCTAssertTrue(masked.contains("끝"))
    }
}
