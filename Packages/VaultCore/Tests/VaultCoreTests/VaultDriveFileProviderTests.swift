import DriveClient
import Foundation
@testable import VaultCore
import VaultCrypto
import XCTest

private struct StubTokenProvider: DriveAccessTokenProviding {
    func accessToken() async throws -> String {
        "dummy-token"
    }
}

/// 파일을 메모리에 두는 가짜 Drive입니다.
final class FakeDrive: DriveHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: DriveFile] = [:]
    private var contents: [String: Data] = [:]
    private var uploads: [String: DriveFile] = [:]
    private var pending: [String: Data] = [:]
    private var createdCount = 0
    /// 켜면 내용 전송(PUT)이 실패합니다.
    var failsUpload = false
    /// 내용 전송(PUT) 전에 암호화된 이름으로 부릅니다. 상태 코드를 돌려주면 그 응답으로 실패합니다.
    var beforeUpload: (@Sendable (String) async throws -> Int?)?
    var changesBody = "{}"

    func add(_ file: DriveFile, data: Data? = nil) {
        lock.withLock {
            files[file.id] = file
            contents[file.id] = data
            files[file.id]?.size = data.map { Int64($0.count) }
        }
    }

    func file(_ id: String) -> DriveFile? {
        lock.withLock { files[id] }
    }

    func data(_ id: String) -> Data? {
        lock.withLock { contents[id] }
    }

    var all: [DriveFile] {
        lock.withLock { Array(files.values) }
    }

    func send(_ request: DriveHTTPRequest) async throws -> DriveHTTPResponse {
        if request.url.host == "upload.example", let beforeUpload,
           let name = lock.withLock({ uploads[request.url.lastPathComponent]?.name }),
           let status = try await beforeUpload(name)
        { // swiftlint:disable:this opening_brace
            return DriveHTTPResponse(statusCode: status)
        }
        return try lock.withLock { try respond(to: request) }
    }

    private func respond(to request: DriveHTTPRequest) throws -> DriveHTTPResponse {
        let query = Dictionary(
            (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        let last = request.url.lastPathComponent
        if request.url.host == "upload.example" {
            return try receive(request, id: last)
        }
        if last == "changes" {
            return query["pageToken"] == "old"
                ? DriveHTTPResponse(statusCode: 400)
                : DriveHTTPResponse(statusCode: 200, body: Data(changesBody.utf8))
        }
        let metadata = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if query["uploadType"] == "resumable" {
            return startUpload(metadata, existingID: last == "files" ? nil : last)
        }
        switch (request.method, last) {
        case ("GET", "files"):
            return try json(DriveFileListResponse(files: files.values.filter { matches($0, query["q"] ?? "") }))
        case ("POST", "files"):
            return try json(create(metadata, mimeType: DriveFile.folderMimeType))
        case ("POST", "copy"):
            let source = request.url.deletingLastPathComponent().lastPathComponent
            let copy = create(metadata, mimeType: "application/octet-stream")
            contents[copy.id] = contents[source]
            return try json(copy)
        default:
            return try handleFile(request, id: last, query: query, metadata: metadata)
        }
    }

    private func handleFile(
        _ request: DriveHTTPRequest,
        id: String,
        query: [String: String],
        metadata: [String: Any]
    ) throws -> DriveHTTPResponse {
        guard var file = files[id] else {
            return DriveHTTPResponse(statusCode: 404)
        }
        if query["alt"] == "media" {
            let bounds = (request.header(forField: "Range") ?? "").dropFirst("bytes=".count).split(separator: "-")
            let data = contents[id] ?? Data()
            return DriveHTTPResponse(
                statusCode: 206,
                body: data.subdata(in: Int(bounds[0])! ..< min(data.count, Int(bounds[1])! + 1))
            )
        }
        file.trashed = metadata["trashed"] as? Bool ?? file.trashed
        file.name = metadata["name"] as? String ?? file.name
        files[id] = file
        return try json(file)
    }

    private func startUpload(_ metadata: [String: Any], existingID: String?) -> DriveHTTPResponse {
        createdCount += 1
        let id = existingID ?? "new-\(createdCount)"
        uploads[id] = DriveFile(
            id: id,
            name: metadata["name"] as? String ?? "",
            mimeType: "application/octet-stream",
            parents: existingID.flatMap { files[$0]?.parents } ?? metadata["parents"] as? [String]
        )
        pending[id] = Data()
        return DriveHTTPResponse(statusCode: 200, headers: ["Location": "https://upload.example/\(id)"])
    }

    private func receive(_ request: DriveHTTPRequest, id: String) throws -> DriveHTTPResponse {
        if failsUpload {
            return DriveHTTPResponse(statusCode: 403)
        }
        pending[id, default: Data()].append(request.body ?? Data())
        let received = pending[id]?.count ?? 0
        let total = Int(request.header(forField: "Content-Range")?.split(separator: "/").last ?? "") ?? 0
        guard received == total, var file = uploads[id] else {
            return DriveHTTPResponse(statusCode: 308, headers: ["Range": "bytes=0-\(received - 1)"])
        }
        file.size = Int64(total)
        files[id] = file
        contents[id] = pending[id]
        return try json(file)
    }

    private func create(_ metadata: [String: Any], mimeType: String) -> DriveFile {
        createdCount += 1
        let file = DriveFile(
            id: "new-\(createdCount)",
            name: metadata["name"] as? String ?? "",
            mimeType: mimeType,
            parents: metadata["parents"] as? [String]
        )
        files[file.id] = file
        return file
    }

    private func matches(_ file: DriveFile, _ query: String) -> Bool {
        !file.trashed
            && query.contains("'\(file.parents?.first ?? "")' in parents")
            && (!query.contains("name = ") || query.contains("name = '\(file.name)'"))
    }

    private func json(_ value: some Encodable) throws -> DriveHTTPResponse {
        try DriveHTTPResponse(statusCode: 200, body: JSONEncoder().encode(value))
    }
}

final class VaultDriveFileProviderTests: XCTestCase {
    private static let crypt = VaultCrypt(password: "file-provider-test", password2: "file-provider-test-2")
    private let drive = FakeDrive()
    private var directory = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("fp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        drive.add(DriveFile(id: "vault", name: "vault", mimeType: DriveFile.folderMimeType, parents: ["root"]))
        try addFolder("folder", name: "문서", parent: "vault")
        try drive.add(remote("a", name: "a.txt", parent: "folder"), data: Self.crypt.encrypt(Data("옛 내용".utf8)))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private var provider: VaultDriveFileProvider {
        VaultDriveFileProvider(
            drive: DriveClient(tokenProvider: StubTokenProvider(), transport: drive),
            crypt: Self.crypt,
            vaultFolderName: "vault"
        )
    }

    private func remote(_ id: String, name: String, parent: String) throws -> DriveFile {
        try DriveFile(
            id: id,
            name: Self.crypt.encryptName(name),
            mimeType: "application/octet-stream",
            parents: [parent]
        )
    }

    private func addFolder(_ id: String, name: String, parent: String) throws {
        var folder = try remote(id, name: name, parent: parent)
        folder.mimeType = DriveFile.folderMimeType
        drive.add(folder)
    }

    private func local(_ data: Data) throws -> URL {
        let url = directory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        return url
    }

    private func assertCollision(
        _ item: VaultFileProviderNewItem,
        with id: String,
        line: UInt = #line
    ) async {
        do {
            _ = try await provider.create(item) { _ in }
            XCTFail("이름 충돌이어야 합니다", line: line)
        } catch let VaultFileProviderError.nameCollision(existing) {
            XCTAssertEqual(existing.id, id, line: line)
        } catch {
            XCTFail("다른 오류", line: line)
        }
    }

    func testCreatesFolderAndMergesOnlyWhenItMayAlreadyExist() async throws {
        let created = try await provider.create(
            VaultFileProviderNewItem(name: "새 폴더", parentID: "folder", isDirectory: true)
        ) { _ in }
        let folder = try XCTUnwrap(created)
        XCTAssertTrue(folder.isDirectory)
        XCTAssertEqual(folder.name, "새 폴더")
        XCTAssertEqual(drive.file(folder.id)?.parents, ["folder"])

        var again = VaultFileProviderNewItem(name: "문서", parentID: nil, isDirectory: true)
        await assertCollision(again, with: "folder")
        again.mayAlreadyExist = true
        let merged = try await provider.create(again) { _ in }
        XCTAssertEqual(merged?.id, "folder")
    }

    func testCreatingFileNeverOverwritesSameName() async throws {
        var item = VaultFileProviderNewItem(name: "A.txt", parentID: "folder", isDirectory: false)
        item.contents = try local(Data("새 내용".utf8))
        await assertCollision(item, with: "a")
        item.contents = try local(Data("옛 내용".utf8))
        let same = try await provider.create(item) { _ in }
        XCTAssertEqual(same?.id, "a")

        let missing = try await provider.create(
            VaultFileProviderNewItem(name: "b.txt", parentID: "folder", isDirectory: false, mayAlreadyExist: true)
        ) { _ in }
        XCTAssertNil(missing)
        XCTAssertEqual(drive.all.count, 3)
    }

    func testReplacingKeepsOldContentsInTrashAndSameID() async throws {
        let new = Data((0 ..< 2_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let old = drive.data("a")
        let item = try await provider.replaceContents(id: "a", with: local(new)) { _ in }
        XCTAssertEqual(item.id, "a")
        XCTAssertEqual(item.parentID, "folder")
        XCTAssertEqual(item.size, Int64(new.count))

        let trashed = drive.all.filter(\.trashed)
        XCTAssertEqual(trashed.count, 1)
        XCTAssertEqual(trashed.first.flatMap { drive.data($0.id) }, old)
        XCTAssertEqual(trashed.first?.name, drive.file("a")?.name)

        let copy = directory.appendingPathComponent("copy")
        _ = try await provider.download(id: "a", to: copy) { _ in }
        XCTAssertEqual(try Data(contentsOf: copy), new)
    }

    func testFailedReplaceLeavesOldFileUntouched() async throws {
        let old = drive.data("a")
        drive.failsUpload = true
        let source = try local(Data(repeating: 7, count: 3_000_000))
        do {
            _ = try await provider.replaceContents(id: "a", with: source) { _ in }
            XCTFail("실패해야 합니다")
        } catch {}
        XCTAssertEqual(drive.data("a"), old)
        XCTAssertEqual(drive.file("a")?.trashed, false)
        XCTAssertEqual(drive.all.count, 3)
    }

    func testRenamingOntoExistingNameIsCollision() async throws {
        try drive.add(remote("b", name: "b.txt", parent: "folder"), data: Self.crypt.encrypt(Data()))
        do {
            _ = try await provider.move(id: "b", toParentID: "folder", newName: "a.txt")
            XCTFail("이름 충돌이어야 합니다")
        } catch let VaultFileProviderError.nameCollision(existing) {
            XCTAssertEqual(existing.id, "a")
        }
        let renamed = try await provider.move(id: "b", toParentID: "folder", newName: "B.txt")
        XCTAssertEqual(renamed.name, "B.txt")
    }

    func testChangesReportOnlyVaultItems() async throws {
        drive.add(DriveFile(id: "outside", name: "outside", mimeType: DriveFile.folderMimeType, parents: ["root"]))
        var trashed = try remote("trashed", name: "t.txt", parent: "folder")
        trashed.trashed = true
        let changed = try [
            remote("a", name: "바뀐 이름.txt", parent: "folder"),
            remote("top", name: "top.txt", parent: "vault"),
            remote("moved-out", name: "m.txt", parent: "outside"),
            DriveFile(id: "plain", name: "내 문서.txt", mimeType: "text/plain", parents: ["vault"]),
            DriveFile(id: "vault", name: "vault", mimeType: DriveFile.folderMimeType, parents: ["root"]),
            trashed,
        ].map { DriveChange(fileId: $0.id, file: $0) }
        let body = DriveChangesResponse(
            changes: changed + [DriveChange(fileId: "gone", removed: true)],
            newStartPageToken: "next"
        )
        drive.changesBody = try String(bytes: JSONEncoder().encode(body), encoding: .utf8) ?? ""

        let changes = try await provider.changes(after: "1")
        XCTAssertEqual(changes.updated.map(\.id), ["a", "top"])
        XCTAssertEqual(changes.updated.map(\.parentID), ["folder", nil])
        XCTAssertEqual(changes.updated.first?.name, "바뀐 이름.txt")
        XCTAssertEqual(changes.deletedIDs, ["moved-out", "plain", "trashed", "gone"])
        XCTAssertEqual(changes.nextToken, "next")
        XCTAssertFalse(changes.hasMore)
    }

    func testHiddenItemsAreNotThereButStillCollide() async throws {
        try addFolder("secret", name: "비밀", parent: "vault")
        try addFolder("inner", name: "안쪽", parent: "secret")
        let provider = VaultDriveFileProvider(
            drive: DriveClient(tokenProvider: StubTokenProvider(), transport: drive),
            crypt: Self.crypt,
            vaultFolderName: "vault",
            hiddenIDs: { ["secret"] }
        )
        let visible = try await provider.children(of: nil).map(\.id)
        XCTAssertEqual(visible, ["folder"])
        do {
            _ = try await provider.item(id: "secret")
            XCTFail("숨긴 항목은 없는 항목이어야 합니다")
        } catch { XCTAssertEqual(error as? DriveError, .notFound) }
        do {
            _ = try await provider.children(of: "secret")
            XCTFail("숨긴 폴더는 열리지 않아야 합니다")
        } catch { XCTAssertEqual(error as? DriveError, .notFound) }
        // 같은 이름으로 만들면 숨긴 폴더와 겹친다고 알립니다.
        do {
            _ = try await provider.create(VaultFileProviderNewItem(name: "비밀", parentID: nil, isDirectory: true)) { _ in }
            XCTFail("이름 충돌이어야 합니다")
        } catch let VaultFileProviderError.nameCollision(existing) {
            XCTAssertEqual(existing.id, "secret")
        }
        // 공유 화면에서 전에 고른 경로로 올리는 것은 그대로 됩니다.
        let target = try await provider.folderID(path: "비밀/안쪽")
        XCTAssertEqual(target, "inner")

        let changed = try [
            remote("secret", name: "비밀", parent: "vault"),
            remote("deep", name: "d.txt", parent: "inner"),
            remote("a", name: "a.txt", parent: "folder"),
        ].map { DriveChange(fileId: $0.id, file: $0) }
        let body = DriveChangesResponse(changes: changed, newStartPageToken: "next")
        drive.changesBody = try String(bytes: JSONEncoder().encode(body), encoding: .utf8) ?? ""
        let changes = try await provider.changes(after: "1")
        XCTAssertEqual(changes.updated.map(\.id), ["a"])
        XCTAssertEqual(changes.deletedIDs, ["secret", "deep"])
    }

    func testPublishedHiddenItemsRoundTrip() throws {
        XCTAssertEqual(PublishedHiddenItems.load(from: directory), PublishedHiddenItems())
        let items = PublishedHiddenItems(ids: ["x"], folderPaths: ["/사진/비밀".decomposedStringWithCanonicalMapping])
        let state = directory.appendingPathComponent("SharedState")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try JSONEncoder().encode(items).write(to: state.appendingPathComponent(PublishedHiddenItems.fileName))
        let loaded = PublishedHiddenItems.load(from: directory)
        XCTAssertEqual(loaded, items)
        XCTAssertTrue(loaded.containsFolder("/사진/비밀"))
        XCTAssertTrue(loaded.containsFolder("/사진/비밀/2026"))
        XCTAssertFalse(loaded.containsFolder("/사진/비밀2"))
        XCTAssertFalse(loaded.containsFolder("/사진"))
    }

    func testOldChangesTokenAsksForFullListing() async {
        do {
            _ = try await provider.changes(after: "old")
            XCTFail("만료 오류여야 합니다")
        } catch {
            XCTAssertEqual(error as? VaultFileProviderError, .changesExpired)
        }
    }
}
