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
/// 전체 복호화 백업 열거(`DecryptedBackupListingProviding`)와 Share
/// 폴더 피커 스냅샷용 폴더 경로 조회를 함께 맡습니다. 이름이
/// 복호화되지 않는 항목은 보관함 항목이 아니라고 보고 제외합니다.
struct DriveVaultListing: DecryptedBackupListingProviding, Sendable {
    let client: DriveClient
    let crypt: VaultCrypt
    var vaultFolderName: String = VaultCoreModule.defaultVaultFolderName

    func allBackupEntries() async throws -> [DecryptedBackupEntry] {
        var entries: [DecryptedBackupEntry] = []
        let check = try await walk(folderID: rootFolderID(), pathPrefix: "") { file, path, _ in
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

    /// 탐색기용 보관함 항목 전체 목록입니다.
    ///
    /// 이름이 복호화되지 않는 항목은 제외합니다. 파일 크기는 암호문
    /// 크기에서 평문 크기로 환산합니다. `parentID`는 부모 폴더의
    /// Drive ID이며, 루트 직속 항목은 보관함 루트 폴더 ID입니다.
    /// - Parameter onPartial: 폴더 깊이 단계를 마칠 때마다 지금까지의
    ///   누적 목록을 전달합니다. 첫 호출은 루트 직속 항목만 담아,
    ///   전체 순회가 끝나기 전에 루트부터 표시할 수 있습니다.
    func browserItems(
        onPartial: (@Sendable ([VaultBrowserItem]) async -> Void)? = nil
    ) async throws -> (rootFolderID: String, items: [VaultBrowserItem]) {
        let rootID = try await rootFolderID()
        var items: [VaultBrowserItem] = []
        let check = try await walk(
            folderID: rootID,
            pathPrefix: "",
            onLevelComplete: {
                if let onPartial {
                    await onPartial(items)
                }
            },
            visit: { file, path, parentID in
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
        )
        AppActivityLog.log(category: .browser, message: check.diagnosticText)
        try Self.requireReadableNames(check)
        return (rootID, items)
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

    /// 폴더 하나의 직속 항목만 조회합니다(재귀하지 않습니다).
    ///
    /// 전체 순회가 끝나기 전에 사용자가 연 폴더를 바로 보여 주기 위한
    /// 경로입니다. 경로와 이름 규칙은 `browserItems`와 같습니다.
    /// - Parameter path: 폴더의 평문 경로입니다. 루트는 `/`입니다.
    func directItems(folderID: String, path: String) async throws -> [VaultBrowserItem] {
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
            let itemPath = pathPrefix + "/" + name
            let plainBytes = file.isFolder
                ? 0
                : (file.size.flatMap { try? VaultCrypt.plainSize(cipherSize: Int($0)) } ?? 0)
            return VaultBrowserItem(
                id: file.id,
                name: VaultPath.lastComponent(of: itemPath),
                isDirectory: file.isFolder,
                size: Int64(plainBytes),
                modifiedAt: file.modifiedTime,
                parentID: folderID,
                path: itemPath
            )
        }
        if path == VaultPath.root {
            try Self.requireReadableNames(check)
        }
        return items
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
    /// 같은 깊이의 폴더 목록은 최대 8개까지 동시에 조회합니다.
    /// 폴더가 많은 보관함에서 순차 조회만으로는 첫 표시까지
    /// 몇 분이 걸릴 수 있기 때문입니다. 방문 순서는 조회 완료
    /// 순서와 무관하게 큐 순서를 유지합니다.
    /// - Returns: 맨 위 폴더 항목의 이름 해독 결과입니다.
    @discardableResult
    private func walk(
        folderID: String,
        pathPrefix: String,
        onLevelComplete: (() async -> Void)? = nil,
        visit: (DriveFile, String, String) -> Void
    ) async throws -> VaultNameCheck {
        var level: [(folderID: String, pathPrefix: String)] = [(folderID, pathPrefix)]
        var rootCheck = VaultNameCheck()
        var isRootLevel = true
        while !level.isEmpty {
            var nextLevel: [(folderID: String, pathPrefix: String)] = []
            var start = 0
            while start < level.count {
                let batch = Array(level[start ..< min(start + 8, level.count)])
                let listings = try await listBatch(batch)
                for (current, files) in listings {
                    for file in files {
                        let name = try? crypt.decryptName(file.name)
                        if isRootLevel {
                            rootCheck.record(decrypted: name != nil)
                        }
                        guard let name else {
                            continue
                        }
                        let path = current.pathPrefix + "/" + name
                        visit(file, path, current.folderID)
                        if file.isFolder {
                            nextLevel.append((file.id, path))
                        }
                    }
                }
                start += batch.count
            }
            level = nextLevel
            isRootLevel = false
            await onLevelComplete?()
        }
        return rootCheck
    }

    /// 폴더 묶음의 자식 목록을 동시에 조회해 입력 순서로 돌려줍니다.
    private func listBatch(
        _ batch: [(folderID: String, pathPrefix: String)]
    ) async throws -> [((folderID: String, pathPrefix: String), [DriveFile])] {
        let client = client
        return try await withThrowingTaskGroup(
            of: (Int, [DriveFile]).self
        ) { group in
            for (index, current) in batch.enumerated() {
                group.addTask {
                    let files = try await client.listAllFiles(
                        options: DriveListOptions(
                            parentID: current.folderID,
                            trashed: false
                        )
                    )
                    return (index, files)
                }
            }
            var byIndex: [Int: [DriveFile]] = [:]
            for try await (index, files) in group {
                byIndex[index] = files
            }
            return batch.enumerated().map { index, current in
                (current, byIndex[index] ?? [])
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
