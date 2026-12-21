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
        let cipherRange = try VaultCrypt.cipherRange(
            plainOffset: Int(clamped.lowerBound),
            plainLength: Int(clamped.count),
            cipherSize: Int(info.cipherBytes)
        )
        let (header, segment) = try await downloadCipher(
            itemID: itemID,
            range: cipherRange,
            info: info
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

    /// 작은 파일을 요청 하나로 받아 통째로 복호화합니다. 크기를 먼저 묻지 않아 왕복이 한 번 줄고,
    /// actor 밖에서 돌아 여러 장을 동시에 풉니다.
    nonisolated func readWholeFile(itemID: String) async throws -> Data {
        try await crypt.decrypt(client.downloadWhole(fileID: itemID))
    }

    /// 파일 헤더와 암호문 구간을 내려받습니다.
    private func downloadCipher(
        itemID: String,
        range: Range<Int>,
        info: ItemInfo
    ) async throws -> (header: Data, segment: Data) {
        let headerByteCount = VaultCryptoModule.headerByteCount
        guard info.header == nil, range.lowerBound == headerByteCount else {
            // 요청마다 첫 응답에 1초쯤 걸리므로 헤더를 기다리지 않고 함께 받습니다.
            async let fileHeader = header(itemID: itemID, info: info)
            async let segment = client.download(
                fileID: itemID,
                offset: Int64(range.lowerBound),
                length: Int64(range.count)
            )
            return try await (fileHeader, segment)
        }
        // 처음부터 읽을 때는 바로 앞의 헤더까지 한 번에 받아 요청을 줄입니다.
        let combined = try await client.download(
            fileID: itemID,
            offset: 0,
            length: Int64(range.upperBound)
        )
        guard combined.count > headerByteCount else {
            throw DriveError.invalidResponse
        }
        let header = combined.subdata(in: 0 ..< headerByteCount)
        itemInfoCache[itemID]?.header = header
        return (header, combined.subdata(in: headerByteCount ..< combined.count))
    }

    private func itemInfo(itemID: String) async throws -> ItemInfo {
        if let cached = itemInfoCache[itemID] {
            return cached
        }
        guard let size = try await client.fileMetadata(id: itemID).size else {
            // 연결 문제가 아니라 메타데이터에 크기가 없는 경우입니다.
            throw DriveError.invalidResponse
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
/// 전체 복호화 백업 열거(`DecryptedBackupListingProviding`)와 탐색기
/// 목록 조회를 함께 맡습니다. 이름이
/// 복호화되지 않는 항목은 보관함 항목이 아니라고 보고 제외합니다.
struct DriveVaultListing: DecryptedBackupListingProviding, Sendable {
    let client: DriveClient
    let crypt: VaultCrypt
    var vaultFolderName: String = VaultCoreModule.defaultVaultFolderName

    func allBackupEntries() async throws -> [DecryptedBackupEntry] {
        var entries: [DecryptedBackupEntry] = []
        let check = try await walk(folderID: rootFolderID(), pathPrefix: "") { file, path, _ in
            // 경량 사본은 보관함 항목이 아니므로 백업 목록에도 넣지 않습니다.
            guard !LiteCopyName.isCompanionName(VaultPath.lastComponent(of: path)) else {
                return
            }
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
        try Self.requireReadableNames(check)
        return entries
    }

    /// 폴더 안의 모든 항목입니다. 폴더를 통째로 내려받을 때 씁니다.
    func descendants(of folder: VaultBrowserItem) async throws -> [VaultBrowserItem] {
        var items: [VaultBrowserItem] = []
        try await walk(folderID: folder.id, pathPrefix: folder.path) { file, path, parentID in
            // 경량 사본은 사용자에게 보이지 않으므로 폴더 내려받기에서도 뺍니다.
            guard !LiteCopyName.isCompanionName(VaultPath.lastComponent(of: path)) else {
                return
            }
            items.append(Self.browserItem(file, path: path, parentID: parentID))
        }
        return items
    }

    /// Drive 파일을 탐색기 항목으로 바꿉니다. 크기는 암호문에서 평문 크기로 환산합니다.
    static func browserItem(_ file: DriveFile, path: String, parentID: String?) -> VaultBrowserItem {
        let plainBytes = file.isFolder
            ? 0
            : (file.size.flatMap { try? VaultCrypt.plainSize(cipherSize: Int($0)) } ?? 0)
        return VaultBrowserItem(
            id: file.id,
            name: VaultPath.lastComponent(of: path),
            isDirectory: file.isFolder,
            size: Int64(plainBytes),
            modifiedAt: file.modifiedTime,
            parentID: parentID,
            path: path
        )
    }

    /// 맨 위 항목이 하나도 해독되지 않으면 빈 목록 대신 오류를 냅니다(#12).
    ///
    /// 저장된 비밀번호가 이 보관함과 맞지 않을 때 아무 안내 없이 폴더가
    /// 사라진 것처럼 보이지 않게 합니다. 로그에는 개수만 남깁니다.
    static func requireReadableNames(_ check: VaultNameCheck) throws {
        guard check.looksLikePasswordMismatch else { return }
        AppActivityLog.log(
            category: .browser,
            level: .error,
            message: "보관함 이름을 하나도 해독하지 못함: \(check.diagnosticText)"
        )
        throw AppServiceError.vaultPasswordMismatch
    }

    /// 폴더 하나의 직속 항목만 조회합니다(재귀하지 않습니다). 경량 사본은 숨깁니다.
    ///
    /// - Parameter path: 폴더의 평문 경로입니다. 루트는 `/`입니다.
    func directItems(folderID: String, path: String) async throws -> [VaultBrowserItem] {
        try await LiteCopyName.shownInVault(allDirectItems(folderID: folderID, path: path))
    }

    /// 폴더 하나의 직속 항목 전부입니다(숨김 경량 사본 포함).
    ///
    /// 화질 버튼이 원본의 사본을 찾거나 낡은 사본을 정리할 때만 씁니다.
    func allDirectItems(folderID: String, path: String) async throws -> [VaultBrowserItem] {
        let files = try await client.listAllFiles(
            options: DriveListOptions(parentID: folderID, trashed: false)
        )
        let pathPrefix = path == VaultPath.root ? "" : path
        var check = VaultNameCheck()
        let items: [VaultBrowserItem] = files.compactMap { file in
            let name = try? crypt.decryptName(file.name)
            check.record(decrypted: name != nil)
            guard let name else {
                return nil
            }
            return Self.browserItem(file, path: pathPrefix + "/" + name, parentID: folderID)
        }
        if path == VaultPath.root {
            try Self.requireReadableNames(check)
        }
        return items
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
                pageSize: 2
            )
        ).files
        guard let root = matches.first else {
            throw AppServiceError.vaultFolderNotFound
        }
        if matches.count > 1 {
            AppActivityLog.log(
                category: .browser,
                level: .warning,
                message: "Drive 맨 위에 보관함 폴더가 2개 이상 있어 첫 번째를 씁니다"
            )
        }
        return root.id
    }

    /// 폴더를 재귀 순회하며 모든 항목을 방문합니다(너비 우선).
    ///
    /// 폴더 200개씩 묶어 조회합니다.
    /// - Returns: 맨 위 폴더 항목의 이름 해독 결과입니다.
    @discardableResult
    private func walk(
        folderID: String,
        pathPrefix: String,
        visit: (DriveFile, String, String) -> Void
    ) async throws -> VaultNameCheck {
        var pending = [NameIndexFolder(id: folderID, path: pathPrefix)]
        var rootCheck = VaultNameCheck()
        while !pending.isEmpty {
            try Task.checkCancellation()
            let batch = Array(pending.prefix(200))
            pending.removeFirst(batch.count)
            for child in try await decryptedChildren(of: batch) {
                if child.parent.id == folderID {
                    rootCheck.record(decrypted: child.name != nil)
                }
                guard let name = child.name else {
                    continue
                }
                let path = child.parent.path + "/" + name
                visit(child.file, path, child.parent.id)
                if child.file.isFolder {
                    pending.append(NameIndexFolder(id: child.file.id, path: path))
                }
            }
        }
        return rootCheck
    }

    private struct DecryptedChild {
        let file: DriveFile
        /// 해독하지 못하면 `nil`입니다.
        let name: String?
        let parent: NameIndexFolder
    }

    private func decryptedChildren(of folders: [NameIndexFolder]) async throws -> [DecryptedChild] {
        let parents = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return try await client.listChildren(ofFolderIDs: folders.map(\.id)).compactMap { file in
            guard let parent = file.parents?.lazy.compactMap({ parents[$0] }).first else {
                return nil
            }
            return DecryptedChild(file: file, name: try? crypt.decryptName(file.name), parent: parent)
        }
    }
}

// MARK: - 검색 색인 원본

extension DriveVaultListing: VaultIndexSource {
    func startChangesToken() async throws -> String {
        try await client.changesStartPageToken()
    }

    func contents(of folders: [NameIndexFolder]) async throws -> [VaultBrowserItem] {
        var rootCheck = VaultNameCheck()
        let rawItems: [VaultBrowserItem] = try await decryptedChildren(of: folders).compactMap { child in
            if child.parent.path == VaultPath.root {
                rootCheck.record(decrypted: child.name != nil)
            }
            return child.name.map { name in
                Self.browserItem(
                    child.file,
                    path: VaultPath.appending(name, to: child.parent.path),
                    parentID: child.parent.id
                )
            }
        }
        try Self.requireReadableNames(rootCheck)
        // 경량 사본은 이름 색인에 넣지 않습니다.
        return LiteCopyName.shownInVault(rawItems)
    }

    func changes(after token: String) async throws -> VaultIndexChangePage {
        let response = try await client.listChanges(pageToken: token)
        guard let nextToken = response.nextPageToken ?? response.newStartPageToken else {
            throw DriveError.invalidResponse
        }
        let changes: [NameIndexRemoteChange] = response.changes.compactMap { change in
            guard let fileID = change.fileId ?? change.file?.id else {
                return nil
            }
            guard !change.removed, let file = change.file, !file.trashed,
                  let name = try? crypt.decryptName(file.name)
            else {
                return .removed(itemID: fileID)
            }
            // 경량 사본은 색인에 넣지 않습니다(예전에 들어 있던 행은 지우게 합니다).
            if LiteCopyName.isCompanionName(name) {
                return .removed(itemID: fileID)
            }
            return .updated(Self.browserItem(
                file,
                path: VaultPath.appending(name, to: VaultPath.root),
                parentID: file.parents?.first
            ))
        }
        return VaultIndexChangePage(
            changes: changes,
            nextToken: nextToken,
            hasMore: response.nextPageToken != nil
        )
    }
}
