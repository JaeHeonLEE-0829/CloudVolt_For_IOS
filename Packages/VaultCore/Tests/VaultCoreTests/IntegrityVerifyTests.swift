import DriveClient
import Foundation
import VaultCore
import VaultCrypto
import XCTest

/// 암호문을 메모리에 들고 있는 읽기 전용 Drive입니다.
private actor FakeVault: IntegrityVerifySource {
    var contents: [String: Data] = [:]
    var children: [DriveFile] = []
    var failure: DriveError?
    /// 이 요청 수를 넘기면 `contents`를 이 값으로 바꿉니다(검사 중 다시 올린 상황).
    var replacement: (afterReads: Int, data: Data)?
    private(set) var readBytes = 0
    private(set) var readCount = 0
    private(set) var peakReads = 0
    private var activeReads = 0

    init(contents: [String: Data] = [:], children: [DriveFile] = [], failure: DriveError? = nil) {
        self.contents = contents
        self.children = children
        self.failure = failure
    }

    func replace(afterReads: Int, data: Data) {
        replacement = (afterReads, data)
    }

    func listChildren(ofFolderIDs folderIDs: [String]) throws -> [DriveFile] {
        if let failure { throw failure }
        return children.filter { file in folderIDs.contains { file.parents?.contains($0) == true } }
    }

    func fileMetadata(id: String, fields _: String) throws -> DriveFile {
        guard let data = contents[id] else { throw DriveError.notFound }
        return DriveFile(id: id, name: "", mimeType: "application/octet-stream", size: Int64(data.count))
    }

    func downloadChunk(fileID: String, range: ClosedRange<Int64>?) async throws -> DriveDownloadChunk {
        activeReads += 1
        peakReads = max(peakReads, activeReads)
        defer { activeReads -= 1 }
        try await Task.sleep(nanoseconds: 1_000_000)
        if let failure { throw failure }
        if let replacement, readCount >= replacement.afterReads {
            contents[fileID] = replacement.data
        }
        readCount += 1
        guard let data = contents[fileID], let range else { throw DriveError.notFound }
        let body = data.subdata(in: Int(range.lowerBound) ..< min(Int(range.upperBound) + 1, data.count))
        readBytes += body.count
        return DriveDownloadChunk(data: body, totalSize: Int64(data.count))
    }
}

final class IntegrityVerifyTests: XCTestCase {
    private static let block = VaultCryptoModule.cipherChunkByteCount
    private let crypt: VaultCrypt = {
        let key = [UInt8](repeating: 7, count: 32)
        let keys = try? VaultCryptKeys(dataKey: key, nameKey: key, nameTweak: [UInt8](repeating: 3, count: 16))
        return VaultCrypt(keys: keys ?? VaultCryptKeys(password: "a", password2: "b"))
    }()

    /// 블록 3개와 조각 하나로 된 암호문입니다.
    private func sample(byte: UInt8 = 1) throws -> Data {
        try crypt.encrypt(Data(repeating: byte, count: 3 * VaultCryptoModule.plainChunkByteCount + 500))
    }

    private func statuses(
        _ vault: FakeVault,
        _ level: IntegrityVerifyLevel,
        listedSizes: [String: Int64] = [:]
    ) async -> [String: IntegrityVerifyStatus] {
        let files = await vault.contents.map { id, data in
            IntegrityVerifyFile(id: id, path: "/\(id)", cipherBytes: listedSizes[id] ?? Int64(data.count))
        }
        let results = await IntegrityVerifier(source: vault, crypt: crypt)
            .run(level: level, files: files) { _, _ in }
        return Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0.status) })
    }

    func testIntactFilesPassEveryLevel() async throws {
        // 빈 파일(헤더만), 작은 파일, 블록 경계에 딱 맞는 파일, 한 번에 다 받지 못하는 파일입니다.
        let large = 66 * VaultCryptoModule.plainChunkByteCount + 1
        let vault = try FakeVault(contents: [
            "empty": crypt.encrypt(Data()),
            "small": crypt.encrypt(Data("안녕".utf8)),
            "exact": crypt.encrypt(Data(repeating: 1, count: 2 * VaultCryptoModule.plainChunkByteCount)),
            "large": crypt.encrypt(Data(repeating: 2, count: large)),
        ])
        for level in IntegrityVerifyLevel.allCases {
            let found = await statuses(vault, level)
            XCTAssertEqual(found, ["empty": .ok, "small": .ok, "exact": .ok, "large": .ok], "\(level)")
        }
    }

    func testTruncatedFiles() async throws {
        let data = try sample()
        let vault = FakeVault(contents: [
            "zero": Data(),
            "impossible": data.prefix(32 + Self.block + 10),
            "cut": data.prefix(data.count - 100),
        ])
        // 크기만 봐서는 나올 수 있는 크기로 잘린 파일을 찾지 못합니다.
        let size = await statuses(vault, .size)
        XCTAssertEqual(size, ["zero": .damaged, "impossible": .damaged, "cut": .ok])
        for level in [IntegrityVerifyLevel.quick, .full] {
            let found = await statuses(vault, level)
            XCTAssertEqual(found, ["zero": .damaged, "impossible": .damaged, "cut": .damaged])
        }
    }

    func testFlippedBytes() async throws {
        func flipped(at offset: Int) throws -> Data {
            var data = try sample()
            data[offset] ^= 1
            return data
        }
        let vault = try FakeVault(contents: [
            "magic": flipped(at: 0),
            "nonce": flipped(at: 20),
            "first": flipped(at: 100),
            "middle": flipped(at: 32 + Self.block + 5),
            "last": flipped(at: sample().count - 1),
        ])
        let quick = await statuses(vault, .quick)
        XCTAssertEqual(
            quick,
            ["magic": .damaged, "nonce": .damaged, "first": .damaged, "middle": .ok, "last": .damaged]
        )
        let full = await statuses(vault, .full)
        XCTAssertEqual(Set(full.values), [.damaged])
    }

    func testNetworkErrorIsNeverDamage() async throws {
        let vault = try FakeVault(contents: ["a": sample()], failure: .networkUnavailable)
        for level in [IntegrityVerifyLevel.quick, .full] {
            let found = await statuses(vault, level)
            XCTAssertEqual(found, ["a": .unchecked])
        }
    }

    func testFileChangedDuringCheckIsNotDamage() async throws {
        // 목록을 읽은 뒤 다른 크기로 바뀐 파일입니다.
        let resized = try FakeVault(contents: ["a": sample()])
        let listed = await statuses(resized, .full, listedSizes: ["a": 5_000])
        XCTAssertEqual(listed, ["a": .unchecked])

        // 첫 블록을 받은 뒤 크기가 같은 새 내용으로 바뀐 파일입니다.
        let replaced = try FakeVault(contents: ["a": sample()])
        try await replaced.replace(afterReads: 1, data: sample(byte: 9))
        let found = await statuses(replaced, .quick)
        XCTAssertEqual(found, ["a": .unchecked])
    }

    func testDownloadEstimateAndConcurrencyLimit() async throws {
        let data = try sample()
        let contents = Dictionary(uniqueKeysWithValues: (0 ..< 12).map { ("\($0)", data) })
        let files = contents.map { IntegrityVerifyFile(id: $0, path: "/\($0)", cipherBytes: Int64($1.count)) }
        let listing = IntegrityVerifyListing(files: files)
        XCTAssertEqual(listing.downloadBytes(level: .size), 0)
        for level in [IntegrityVerifyLevel.quick, .full] {
            let vault = FakeVault(contents: contents)
            _ = await statuses(vault, level)
            let readBytes = await vault.readBytes
            let peak = await vault.peakReads
            XCTAssertLessThanOrEqual(Int64(readBytes), listing.downloadBytes(level: level))
            XCTAssertLessThanOrEqual(peak, 4)
        }
        XCTAssertEqual(listing.downloadBytes(level: .full), Int64(12 * data.count))
    }

    func testCancelReturnsOnlyCheckedFiles() async throws {
        let data = try crypt.encrypt(Data("a".utf8))
        let files = (0 ..< 2_000).map { IntegrityVerifyFile(id: "a", path: "/\($0)", cipherBytes: Int64(data.count)) }
        let verifier = IntegrityVerifier(source: FakeVault(contents: ["a": data]), crypt: crypt)
        let task = Task { await verifier.run(level: .full, files: files) { _, _ in } }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let results = await task.value
        XCTAssertLessThan(results.count, files.count)
        XCTAssertTrue(results.allSatisfy { $0.status == .ok })
    }

    func testListingWalksSubfoldersAndCountsUnreadableNames() async throws {
        func file(_ id: String, _ name: String, in parent: String, size: Int64? = 40) throws -> DriveFile {
            try DriveFile(
                id: id,
                name: crypt.encryptName(name),
                mimeType: size == nil ? DriveFile.folderMimeType : "application/octet-stream",
                size: size,
                parents: [parent]
            )
        }
        let vault = try FakeVault(contents: ["c": Data(count: 33)], children: [
            file("sub", "하위", in: "root", size: nil),
            file("a", "가.txt", in: "root"),
            file("b", "나.txt", in: "sub"),
            DriveFile(id: "x", name: "plain.txt", mimeType: "text/plain", size: 1, parents: ["sub"]),
        ])
        let verifier = IntegrityVerifier(source: vault, crypt: crypt)
        let folder = VaultBrowserItem(id: "root", name: "사진", isDirectory: true, path: "/사진")
        let listing = try await verifier.list(folder) { _ in }
        XCTAssertEqual(listing.files.map(\.path), ["/사진/가.txt", "/사진/하위/나.txt"])
        XCTAssertEqual(listing.unreadableNameCount, 1)

        let single = VaultBrowserItem(id: "c", name: "다.txt", isDirectory: false, path: "/다.txt")
        let files = try await verifier.list(single) { _ in }.files
        XCTAssertEqual(files, [IntegrityVerifyFile(id: "c", path: "/다.txt", cipherBytes: 33)])
    }
}
