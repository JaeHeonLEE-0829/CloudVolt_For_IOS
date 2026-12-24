import DriveClient
import Foundation
import VaultCore
import VaultCrypto
import XCTest

/// 휴지통 Mock Drive 서비스입니다. 실제 Drive 호출 없이 엔진 정책을 검증합니다.
final class MockTrashService: TrashDriveServicing, @unchecked Sendable {
    private let lock = NSLock()
    var trashedFiles: [DriveFile] = [] {
        didSet { trashedIndex = Dictionary(uniqueKeysWithValues: trashedFiles.enumerated().map { ($1.id, $0) }) }
    }

    private var trashedIndex: [String: Int] = [:]
    var pageSize = 1_000
    var pageDelay: Duration = .zero
    /// 조각별로 돌려줄 오류입니다.
    var pageError: (@Sendable (DriveListSlice) -> DriveError?)?
    private(set) var pageRequests: [DriveListSlice] = []
    private(set) var metadataRequests: [String] = []
    private(set) var runningDeletes = 0
    private(set) var mostRunningDeletes = 0
    var childrenByParent: [String: [DriveFile]] = [:]
    var metadataError: DriveError?
    /// 항목별로 영구 삭제가 실패할 이유입니다.
    var deleteErrors: [String: DriveError] = [:]
    private(set) var deleteAttemptCount = 0
    private(set) var restoredIDs: [String] = []
    private(set) var renamedNames: [String: String] = [:]
    private(set) var deletedIDs: [String] = []

    func trashPage(of slice: DriveListSlice, pageToken: String?) async throws -> DriveFileListResponse {
        lock.withLock { pageRequests.append(slice) }
        try await Task.sleep(for: pageDelay)
        if let error = pageError?(slice) {
            throw error
        }
        return lock.withLock {
            let all = slice.kind == .liveFolders ? childrenByParent.values.flatMap(\.self) : trashedFiles
            let start = pageToken.flatMap(Int.init) ?? 0
            let matches = all.filter { file in
                let time = file.modifiedTime ?? .distantPast
                return file.trashed == (slice.kind != .liveFolders)
                    && file.isFolder == (slice.kind != .trashedFiles)
                    && slice.from.map { time >= $0 } ?? true
                    && slice.to.map { time < $0 } ?? true
            }
            let end = min(start + pageSize, matches.count)
            return DriveFileListResponse(
                files: Array(matches[min(start, end) ..< end]),
                nextPageToken: end < matches.count ? String(end) : nil
            )
        }
    }

    func children(ofParentID parentID: String) async throws -> [DriveFile] {
        lock.withLock { childrenByParent[parentID] ?? [] }
    }

    func fileMetadata(id: String) async throws -> DriveFile {
        if let metadataError {
            throw metadataError
        }
        let file = lock.withLock {
            metadataRequests.append(id)
            return trashedIndex[id].map { trashedFiles[$0] }
                ?? childrenByParent.values.flatMap(\.self).first { $0.id == id }
        }
        guard let file else {
            throw DriveError.notFound
        }
        return file
    }

    func restoreFromTrash(fileID: String) async throws {
        lock.withLock {
            restoredIDs.append(fileID)
            if let index = trashedIndex[fileID] {
                trashedFiles[index].trashed = false
            }
        }
    }

    func rename(fileID: String, encryptedName: String) async throws {
        lock.withLock { renamedNames[fileID] = encryptedName }
    }

    func deletePermanently(fileID: String) async throws {
        lock.withLock {
            runningDeletes += 1
            mostRunningDeletes = max(mostRunningDeletes, runningDeletes)
        }
        await Task.yield()
        try lock.withLock {
            runningDeletes -= 1
            deleteAttemptCount += 1
            if let error = deleteErrors[fileID] {
                throw error
            }
            deletedIDs.append(fileID)
        }
    }
}

final class TrashEngineTests: XCTestCase {
    /// 키 파생이 느려 시험마다 새로 만들지 않습니다.
    private static let sharedCrypt = VaultCrypt(password: "dummy-password", password2: "")
    private let crypt = TrashEngineTests.sharedCrypt
    private let vaultRootID = "vault-root"

    private func encryptedFile(
        id: String,
        name: String,
        folder: Bool = false,
        parentID: String,
        trashed: Bool = true,
        trashedAt: Date? = Date(timeIntervalSince1970: 1_800_000_000),
        size: Int64 = 100
    ) throws -> DriveFile {
        try DriveFile(
            id: id,
            name: crypt.encryptName(name),
            mimeType: folder ? DriveFile.folderMimeType : "application/octet-stream",
            size: folder ? nil : size,
            modifiedTime: Date(timeIntervalSince1970: 1_700_000_000),
            parents: [parentID],
            trashed: trashed,
            trashedTime: trashed ? trashedAt : nil,
            explicitlyTrashed: trashed
        )
    }

    func testListingDecryptsNamesAndOriginalPath() async throws {
        let service = MockTrashService()
        let folder = try encryptedFile(
            id: "folder-1",
            name: "사진",
            folder: true,
            parentID: vaultRootID
        )
        let photo = try encryptedFile(
            id: "file-1",
            name: "여행 사진.jpg",
            parentID: "folder-1",
            trashedAt: Date(timeIntervalSince1970: 1_800_100_000)
        )
        var undecryptable = try encryptedFile(
            id: "file-2",
            name: "메모.txt",
            parentID: vaultRootID,
            trashedAt: Date(timeIntervalSince1970: 1_800_200_000)
        )
        undecryptable.name = "not-a-valid-encrypted-name!!"
        service.trashedFiles = [folder, photo, undecryptable]

        let engine = VaultTrashEngine(
            service: service,
            crypt: crypt,
            vaultRootID: vaultRootID
        )
        let listing = try await engine.loadListing()
        XCTAssertEqual(listing.items.count, 3)
        XCTAssertEqual(listing.undecryptableCount, 1)
        // 삭제 시각 최신순
        XCTAssertEqual(listing.items.map(\.id), ["file-2", "file-1", "folder-1"])

        let photoItem = try XCTUnwrap(listing.items.first { $0.id == "file-1" })
        XCTAssertEqual(photoItem.decryptedName, "여행 사진.jpg")
        XCTAssertEqual(photoItem.originalPath, "/사진/여행 사진.jpg")
        XCTAssertEqual(photoItem.size, 100)
        XCTAssertNotNil(photoItem.trashedAt)

        let broken = try XCTUnwrap(listing.items.first { $0.id == "file-2" })
        XCTAssertNil(broken.decryptedName)
        XCTAssertEqual(broken.displayName, "복호화할 수 없는 항목")
        XCTAssertFalse(broken.displayName.contains("not-a-valid"))
    }

    /// 예전 상한(20,000개)을 넘어도 모두 보이고 한 번에 비워져야 합니다.
    func testLargeTrashIsFullyListedAndEmptied() async throws {
        let service = MockTrashService()
        var file = try encryptedFile(id: "file", name: "메모.txt", parentID: vaultRootID)
        // 이름을 풀 수 없는 항목은 빨리 끝나 많이 만들어도 시험이 느려지지 않습니다.
        file.name = "broken"
        service.trashedFiles = (0 ... 20_000).map { index in
            var copy = file
            copy.id = "file-\(index)"
            return copy
        }
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        let listing = try await engine.loadListing()
        XCTAssertEqual(listing.items.count, 20_001)
        XCTAssertEqual(listing.undecryptableCount, 20_001)
        try await engine.emptyTrash()
        XCTAssertEqual(Set(service.deletedIDs).count, 20_001)
    }

    /// 하나만 실패하면 나머지는 계속 지우고, 요청이 막히면 멈춘 뒤 남은 개수를 알립니다.
    func testEmptyTrashReportsRemainingItems() async throws {
        for (error, stops) in [(DriveError.forbidden, false), (.rateLimited(retryAfterSeconds: nil), true)] {
            let service = MockTrashService()
            service.trashedFiles = try (0 ..< 40).map { index in
                try encryptedFile(
                    id: "file-\(index)",
                    name: "파일\(index).txt",
                    parentID: vaultRootID,
                    trashedAt: Date(timeIntervalSince1970: Double(1_800_000_000 - index))
                )
            }
            service.deleteErrors = ["file-1": error]
            let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
            do {
                try await engine.emptyTrash()
                XCTFail("남은 항목을 알려야 합니다")
            } catch let failure {
                let message = (failure as? LocalizedError)?.errorDescription ?? ""
                let remaining = 40 - service.deletedIDs.count
                XCTAssertTrue(message.hasPrefix("휴지통 항목 \(remaining)개가 아직 남아 있어요."), message)
            }
            if stops {
                XCTAssertLessThan(service.deleteAttemptCount, 12)
            } else {
                XCTAssertEqual(service.deletedIDs.count, 39)
            }
            XCTAssertLessThanOrEqual(service.mostRunningDeletes, 4)
        }
    }

    func testRestoreConflictNeverOverwrites() async throws {
        let service = MockTrashService()
        let trashedMemo = try encryptedFile(
            id: "file-1",
            name: "메모.txt",
            parentID: vaultRootID
        )
        let existingMemo = try encryptedFile(
            id: "file-2",
            name: "메모.txt",
            parentID: vaultRootID,
            trashed: false
        )
        service.trashedFiles = [trashedMemo]
        service.childrenByParent[vaultRootID] = [existingMemo]
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        let listing = try await engine.loadListing()

        let failed = await engine.restore(items: listing.items, policy: .failOnConflict)
        XCTAssertTrue(failed.succeededIDs.isEmpty)
        XCTAssertEqual(failed.failures.count, 1)
        XCTAssertTrue(service.restoredIDs.isEmpty)
        XCTAssertTrue(service.deletedIDs.isEmpty)

        let keptBoth = await engine.restore(items: listing.items, policy: .keepBoth)
        XCTAssertEqual(keptBoth.succeededIDs, ["file-1"])
        XCTAssertEqual(service.restoredIDs, ["file-1"])
        let renamed = try XCTUnwrap(service.renamedNames["file-1"])
        XCTAssertEqual(try crypt.decryptName(renamed), "메모 (1).txt")
    }

    func testRestoreWithoutConflictAndDeleteAndEmpty() async throws {
        let service = MockTrashService()
        service.trashedFiles = try [
            encryptedFile(id: "file-1", name: "메모.txt", parentID: vaultRootID),
            encryptedFile(id: "file-2", name: "사진.jpg", parentID: vaultRootID),
            encryptedFile(id: "file-3", name: "음악.mp3", parentID: vaultRootID),
        ]
        service.childrenByParent[vaultRootID] = []
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        let listing = try await engine.loadListing()

        let restored = await engine.restore(items: [listing.items[0]])
        XCTAssertTrue(restored.isFullySuccessful)
        let deleted = await engine.deletePermanently(items: [listing.items[1]])
        XCTAssertTrue(deleted.isFullySuccessful)
        XCTAssertEqual(service.deletedIDs, ["file-2"])
        // 지난 목록에서 골랐어도 그 사이 되살린 항목은 지우지 않습니다.
        let stale = await engine.deletePermanently(items: [listing.items[0]])
        XCTAssertEqual(stale.failures.count, 1)
        // 비우기는 계정 전체 API가 아니라 보관함 항목별 영구 삭제입니다.
        try await engine.emptyTrash()
        XCTAssertEqual(Set(service.deletedIDs), ["file-2", "file-3"])
    }

    func testUndecryptableRestoreUsesEncryptedNameConflictCheck() async throws {
        let service = MockTrashService()
        var broken = try encryptedFile(id: "file-1", name: "메모.txt", parentID: vaultRootID)
        broken.name = "broken-encrypted-name"
        service.trashedFiles = [broken]
        service.childrenByParent[vaultRootID] = []
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        let listing = try await engine.loadListing()
        let result = await engine.restore(items: listing.items)
        XCTAssertTrue(result.isFullySuccessful)

        // 같은 암호화 이름의 형제가 있으면 충돌로 막습니다.
        var sibling = broken
        sibling.id = "file-2"
        sibling.trashed = false
        service.childrenByParent[vaultRootID] = [sibling]
        let blocked = await engine.restore(items: listing.items)
        XCTAssertEqual(blocked.failures.count, 1)
    }

    func testDeepChainExceedsDepthAndBlocksRestore() async throws {
        let service = MockTrashService()
        var files: [DriveFile] = []
        var parentID = vaultRootID
        for depth in 0 ... 62 {
            let id = "folder-\(depth)"
            try files.append(
                encryptedFile(
                    id: id,
                    name: "폴더\(depth)",
                    folder: true,
                    parentID: parentID
                )
            )
            parentID = id
        }
        service.trashedFiles = files
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        let listing = try await engine.loadListing()
        let deepest = try XCTUnwrap(listing.items.first { $0.id == "folder-62" })
        XCTAssertGreaterThan(deepest.depth, VaultTrashEngine.maximumDepth)
        let result = await engine.restore(items: [deepest])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(service.restoredIDs.isEmpty)
    }

    func testListingExcludesItemsOutsideVault() async throws {
        let service = MockTrashService()
        let vaultFile = try encryptedFile(
            id: "file-1",
            name: "메모.txt",
            parentID: vaultRootID
        )
        // 살아 있는 보관함 하위 폴더 안의 삭제 항목도 포함됩니다.
        let liveFolder = try encryptedFile(
            id: "live-folder",
            name: "사진",
            folder: true,
            parentID: vaultRootID,
            trashed: false
        )
        let nestedFile = try encryptedFile(
            id: "file-2",
            name: "여행.jpg",
            parentID: "live-folder"
        )
        // 보관함 밖(부모 체인이 루트로 이어지지 않음) 항목은 제외됩니다.
        var outsideFile = try encryptedFile(
            id: "file-3",
            name: "개인.txt",
            parentID: "outside-folder"
        )
        outsideFile.name = "plain-outside-name.txt"
        service.trashedFiles = [vaultFile, nestedFile, outsideFile]
        service.childrenByParent[vaultRootID] = [liveFolder]
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)

        let listing = try await engine.loadListing()
        XCTAssertEqual(Set(listing.items.map(\.id)), ["file-1", "file-2"])
        XCTAssertEqual(listing.items.count, 2)
        // 살아 있는 폴더에서 지운 항목도 원래 위치를 보여 줍니다.
        XCTAssertEqual(listing.items.first { $0.id == "file-2" }?.originalPath, "/사진/여행.jpg")

        // 비우기도 보관함 항목만 지웁니다.
        try await engine.emptyTrash()
        XCTAssertEqual(Set(service.deletedIDs), ["file-1", "file-2"])
    }

    func testDeletePermanentlyBlocksOutsideVaultItem() async {
        let service = MockTrashService()
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        let outsideItem = VaultTrashItem(
            id: "file-9",
            decryptedName: "개인.txt",
            originalPath: nil,
            isDirectory: false,
            parentID: "outside-folder",
            encryptedName: "plain-outside-name.txt"
        )
        let result = await engine.deletePermanently(items: [outsideItem])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(service.deletedIDs.isEmpty)
    }
}

extension TrashEngineTests {
    func testRecentMarkers() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let item = VaultTrashItem(
            id: "file-1",
            decryptedName: "메모.txt",
            originalPath: "/메모.txt",
            isDirectory: false,
            trashedAt: now.addingTimeInterval(-3_600),
            encryptedName: "encrypted"
        )
        let marker = try XCTUnwrap(TrashActivityMarker.recentlyDeleted(item: item))
        XCTAssertEqual(marker.kind, .deleted)
        XCTAssertTrue(marker.isRecent(now: now))
        XCTAssertFalse(marker.isRecent(now: now.addingTimeInterval(25 * 3_600)))
    }

    /// 상위 폴더를 확인하다 연결이 끊기면 "빈 휴지통"이나 "비웠어요"로 보이면 안 됩니다.
    func testConnectionFailureIsNotReportedAsEmptyTrash() async throws {
        let service = MockTrashService()
        service.trashedFiles = try [encryptedFile(id: "file-1", name: "메모.txt", parentID: "live-folder")]
        service.metadataError = .networkUnavailable
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        do {
            try await engine.emptyTrash()
            XCTFail("연결 오류를 알려야 합니다")
        } catch {
            XCTAssertEqual(error as? DriveError, .networkUnavailable)
        }
        XCTAssertTrue(service.deletedIDs.isEmpty)
    }

    /// 휴지통에 있는 폴더와 그 안의 항목을 함께 다룰 때의 순서입니다.
    func testFolderAndChildRestoreAndDeleteOrder() async throws {
        let service = MockTrashService()
        service.trashedFiles = try [
            encryptedFile(id: "file-1", name: "여행.jpg", parentID: "folder-1"),
            encryptedFile(id: "folder-1", name: "사진", folder: true, parentID: vaultRootID),
        ]
        let engine = VaultTrashEngine(service: service, crypt: crypt, vaultRootID: vaultRootID)
        let items = try await engine.loadListing().items

        // 폴더가 휴지통에 있으면 안의 항목만 되살릴 수 없습니다.
        let childOnly = await engine.restore(items: items.filter { $0.id == "file-1" })
        XCTAssertEqual(childOnly.failures.count, 1)
        XCTAssertTrue(service.restoredIDs.isEmpty)

        let deleted = await engine.deletePermanently(items: items.reversed())
        XCTAssertTrue(deleted.isFullySuccessful)
        XCTAssertEqual(service.deletedIDs, ["file-1", "folder-1"])

        let both = await engine.restore(items: items)
        XCTAssertTrue(both.isFullySuccessful)
        XCTAssertEqual(service.restoredIDs, ["folder-1", "file-1"])
    }
}
