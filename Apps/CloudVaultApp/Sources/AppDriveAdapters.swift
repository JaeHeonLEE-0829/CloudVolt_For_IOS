import DriveClient
import Foundation
import VaultCore
import VaultCrypto
import VaultMedia

/// Drive Range 다운로드 + 구간 복호화로 평문을 공급하는 어댑터입니다.
///
/// `MediaDataProvider` 경계 뒤에서, 요청 구간에 필요한 암호문 블록과
/// 헤더(32바이트)만 받아 복호화합니다. 전체 파일을 내려받지 않으므로
/// 동영상 썸네일·스트리밍의 블록 캐시와 함께 쓸 수 있습니다.
/// 항목 ID(Drive fileId)는 로그·오류 메시지에 넣지 않습니다.
actor DriveMediaDataProvider: MediaDataProvider {
    private struct ItemInfo {
        var cipherBytes: Int64
        var header: Data?
    }

    private let client: DriveClient
    private let crypt: VaultCrypt
    private var itemInfoCache: [String: ItemInfo] = [:]

    init(client: DriveClient, crypt: VaultCrypt) {
        self.client = client
        self.crypt = crypt
    }

    func plainSize(itemID: String) async throws -> Int64 {
        let info = try await itemInfo(itemID: itemID)
        return try Int64(VaultCrypt.plainSize(cipherSize: Int(info.cipherBytes)))
    }

    func readPlainRange(itemID: String, range: Range<Int64>) async throws -> Data {
        guard range.lowerBound >= 0, !range.isEmpty else {
            return Data()
        }
        let info = try await itemInfo(itemID: itemID)
        let totalPlain = try Int64(VaultCrypt.plainSize(cipherSize: Int(info.cipherBytes)))
        let clamped = range.lowerBound ..< min(range.upperBound, totalPlain)
        guard !clamped.isEmpty else {
            return Data()
        }
        let header = try await header(itemID: itemID, info: info)
        let cipherRange = try VaultCrypt.cipherRange(
            plainOffset: Int(clamped.lowerBound),
            plainLength: Int(clamped.count),
            cipherSize: Int(info.cipherBytes)
        )
        let segment = try await client.download(
            fileID: itemID,
            offset: Int64(cipherRange.lowerBound),
            length: Int64(cipherRange.count)
        )
        let firstBlock = Int(clamped.lowerBound)
            / VaultCryptoModule.plainChunkByteCount
        var decryptor = try VaultStreamDecryptor(
            keys: crypt.keys,
            header: header,
            startingBlockIndex: firstBlock
        )
        var plain = Data()
        var offset = 0
        while offset < segment.count {
            let end = min(
                offset + VaultCryptoModule.cipherChunkByteCount,
                segment.count
            )
            plain += try decryptor.decryptChunk(segment.subdata(in: offset ..< end))
            offset = end
        }
        let inBlockOffset = Int(clamped.lowerBound)
            % VaultCryptoModule.plainChunkByteCount
        let available = plain.count - inBlockOffset
        let length = min(Int(clamped.count), max(available, 0))
        return plain.subdata(in: inBlockOffset ..< inBlockOffset + length)
    }

    private func itemInfo(itemID: String) async throws -> ItemInfo {
        if let cached = itemInfoCache[itemID] {
            return cached
        }
        guard let size = try await client.fileMetadata(id: itemID).size else {
            throw AppServiceError.notConnected
        }
        let info = ItemInfo(cipherBytes: size, header: nil)
        itemInfoCache[itemID] = info
        return info
    }

    private func header(itemID: String, info: ItemInfo) async throws -> Data {
        if let header = info.header {
            return header
        }
        let header = try await client.download(
            fileID: itemID,
            offset: 0,
            length: Int64(VaultCryptoModule.headerByteCount)
        )
        itemInfoCache[itemID]?.header = header
        return header
    }
}

/// Drive 보관함을 재귀 열거하는 어댑터입니다.
///
/// 전체 복호화 백업 열거(`DecryptedBackupListingProviding`)와 Share
/// 폴더 피커 스냅샷용 폴더 경로 조회를 함께 맡습니다. 이름이
/// 복호화되지 않는 항목은 보관함 항목이 아니라고 보고 제외합니다.
struct DriveVaultListing: DecryptedBackupListingProviding, Sendable {
    let client: DriveClient
    let crypt: VaultCrypt
    var vaultFolderName: String = VaultCoreModule.defaultVaultFolderName

    func allBackupEntries() async throws -> [DecryptedBackupEntry] {
        var entries: [DecryptedBackupEntry] = []
        try await walk(folderID: rootFolderID(), pathPrefix: "") { file, path, _ in
            let cipherBytes = file.isFolder ? nil : file.size
            let plainBytes = cipherBytes.flatMap {
                try? VaultCrypt.plainSize(cipherSize: Int($0))
            } ?? 0
            entries.append(
                DecryptedBackupEntry(
                    id: file.id,
                    relativePath: path,
                    isDirectory: file.isFolder,
                    plainBytes: Int64(plainBytes),
                    cipherBytes: cipherBytes,
                    modifiedAt: file.modifiedTime
                )
            )
        }
        return entries
    }

    /// 탐색기용 보관함 항목 전체 목록입니다.
    ///
    /// 이름이 복호화되지 않는 항목은 제외합니다. 파일 크기는 암호문
    /// 크기에서 평문 크기로 환산합니다. `parentID`는 부모 폴더의
    /// Drive ID이며, 루트 직속 항목은 보관함 루트 폴더 ID입니다.
    func browserItems() async throws -> (rootFolderID: String, items: [VaultBrowserItem]) {
        let rootID = try await rootFolderID()
        var items: [VaultBrowserItem] = []
        try await walk(folderID: rootID, pathPrefix: "") { file, path, parentID in
            let plainBytes = file.isFolder
                ? 0
                : (file.size.flatMap { try? VaultCrypt.plainSize(cipherSize: Int($0)) } ?? 0)
            items.append(
                VaultBrowserItem(
                    id: file.id,
                    name: VaultPath.lastComponent(of: path),
                    isDirectory: file.isFolder,
                    size: Int64(plainBytes),
                    modifiedAt: file.modifiedTime,
                    parentID: parentID,
                    path: path
                )
            )
        }
        return (rootID, items)
    }

    /// 보관함 폴더 경로 목록입니다(루트 제외, `/사진/2026` 형태).
    func folderPaths() async throws -> [String] {
        var paths: [String] = []
        try await walkFolders(folderID: rootFolderID(), pathPrefix: "") { path in
            paths.append(path)
        }
        return paths.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    // MARK: - 재귀 조회

    /// Drive 루트에서 보관함 폴더 ID를 찾습니다.
    func rootFolderID() async throws -> String {
        let matches = try await client.listFiles(
            options: DriveListOptions(
                parentID: "root",
                nameEquals: vaultFolderName,
                mimeType: DriveFile.folderMimeType,
                trashed: false,
                pageSize: 1
            )
        ).files
        guard let root = matches.first else {
            throw AppServiceError.notConnected
        }
        return root.id
    }

    /// 폴더를 재귀 순회하며 모든 항목을 방문합니다(너비 우선).
    private func walk(
        folderID: String,
        pathPrefix: String,
        visit: (DriveFile, String, String) -> Void
    ) async throws {
        var queue: [(folderID: String, pathPrefix: String)] = [(folderID, pathPrefix)]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let files = try await client.listAllFiles(
                options: DriveListOptions(parentID: current.folderID, trashed: false)
            )
            for file in files {
                guard let name = try? crypt.decryptName(file.name) else {
                    continue
                }
                let path = current.pathPrefix + "/" + name
                visit(file, path, current.folderID)
                if file.isFolder {
                    queue.append((file.id, path))
                }
            }
        }
    }

    /// 폴더만 재귀 순회합니다(파일 목록은 받지 않습니다).
    private func walkFolders(
        folderID: String,
        pathPrefix: String,
        visit: (String) -> Void
    ) async throws {
        var queue: [(folderID: String, pathPrefix: String)] = [(folderID, pathPrefix)]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let folders = try await client.listAllFiles(
                options: DriveListOptions(
                    parentID: current.folderID,
                    mimeType: DriveFile.folderMimeType,
                    trashed: false
                )
            )
            for folder in folders {
                guard let name = try? crypt.decryptName(folder.name) else {
                    continue
                }
                let path = current.pathPrefix + "/" + name
                visit(path)
                queue.append((folder.id, path))
            }
        }
    }
}
