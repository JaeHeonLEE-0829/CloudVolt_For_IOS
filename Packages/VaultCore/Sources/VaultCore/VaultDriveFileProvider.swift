import DriveClient
import Foundation
import VaultCrypto

/// Google Drive 보관함을 코어 경계 `VaultFileProviding`으로 노출합니다.
///
/// 이름·내용 암복호화는 `VaultCrypt`(rclone crypt 호환), 원격 연산은
/// `DriveClient`에 맡깁니다. 항목 식별자는 Drive 파일 ID이며, 루트
/// (`parentID == nil`)는 Drive 안 보관함 폴더(`vault` 기본값)입니다.
/// 이름이 복호화되지 않는 항목은 보관함 항목이 아니라고 보고 열거에서
/// 제외합니다. 삭제는 영구 삭제가 아니라 휴지통 이동입니다.
public actor VaultDriveFileProvider: VaultFileProviding {
    private let drive: DriveClient
    private let crypt: VaultCrypt
    private let vaultFolderName: String
    /// 이 기기에서 숨긴 항목의 ID입니다. 숨긴 것과 그 안의 것은 없는 항목으로 다룹니다.
    private let hiddenIDs: @Sendable () -> Set<String>
    private var cachedRootFolderID: String?

    public init(
        drive: DriveClient,
        crypt: VaultCrypt,
        vaultFolderName: String,
        hiddenIDs: @escaping @Sendable () -> Set<String> = { [] }
    ) {
        self.drive = drive
        self.crypt = crypt
        self.vaultFolderName = vaultFolderName
        self.hiddenIDs = hiddenIDs
    }

    // MARK: - 열거·조회

    public func children(of parentID: String?) async throws -> [VaultFileProviderItemModel] {
        let hidden = hiddenIDs()
        if let parentID, hidden.contains(parentID) {
            throw DriveError.notFound
        }
        return try await allChildren(of: parentID).filter { !hidden.contains($0.id) }
    }

    /// 숨긴 항목도 넣은 목록입니다. 이름이 겹치는지 볼 때 씁니다.
    private func allChildren(of parentID: String?) async throws -> [VaultFileProviderItemModel] {
        let parentDriveID = try await driveFolderID(forParentID: parentID)
        let files = try await drive.listAllFiles(
            options: DriveListOptions(parentID: parentDriveID, trashed: false)
        )
        return files.compactMap { file in
            guard let model = try? model(for: file, parentID: parentID),
                  !LiteCopyName.isCompanionName(model.name)
            else {
                return nil
            }
            return model
        }
    }

    public func item(id: String) async throws -> VaultFileProviderItemModel {
        let rootID = try await rootFolderID()
        if id == rootID {
            return VaultFileProviderItemModel(
                id: id,
                parentID: nil,
                name: "CloudVault",
                isDirectory: true,
                size: 0
            )
        }
        guard !hiddenIDs().contains(id) else {
            throw DriveError.notFound
        }
        let file = try await drive.fileMetadata(id: id)
        guard !file.trashed else {
            throw DriveError.notFound
        }
        let parentDriveID = file.parents?.first
        return try model(
            for: file,
            parentID: parentDriveID == rootID ? nil : parentDriveID
        )
    }

    // MARK: - 이동·이름변경·삭제

    public func move(
        id: String,
        toParentID: String?,
        newName: String?
    ) async throws -> VaultFileProviderItemModel {
        let targetParentDriveID = try await driveFolderID(forParentID: toParentID)
        let current = try await drive.fileMetadata(id: id)
        let currentParents = current.parents ?? []
        let oldParentID = currentParents.first
        let oldName = try? decryptName(of: current)
        let finalName = try newName ?? decryptName(of: current)
        if let existing = try await child(named: finalName, of: toParentID, except: id) {
            throw VaultFileProviderError.nameCollision(existing: existing)
        }
        // 경량 사본은 원본이 바뀔 이름·폴더를 따라갑니다. 목록은 옮기기 전에 읽어 둡니다.
        var siblings: [(file: DriveFile, name: String)] = []
        if !current.isFolder, let oldParentID {
            siblings = await namedChildren(ofFolderID: oldParentID)
        }
        // 이름만 바꾸는 경우 같은 부모를 더하고 빼지 않도록 맞춥니다.
        let addParents = currentParents.contains(targetParentDriveID)
            ? []
            : [targetParentDriveID]
        let removeParents = currentParents.filter { $0 != targetParentDriveID }
        let encryptedName = try newName.map {
            try crypt.encryptName($0.precomposedStringWithCanonicalMapping)
        }
        let updated = try await drive.updateMetadata(
            fileID: id,
            name: encryptedName,
            addParents: addParents,
            removeParents: removeParents
        )
        if !current.isFolder, let oldName {
            await moveCompanions(
                oldSourceName: oldName,
                newSourceName: finalName.precomposedStringWithCanonicalMapping,
                siblings: siblings,
                oldParentID: oldParentID,
                targetParentID: targetParentDriveID
            )
        }
        return try model(for: updated, parentID: toParentID)
    }

    public func delete(id: String) async throws {
        let info = try? await drive.fileMetadata(id: id)
        var companions: [DriveFile] = []
        // swiftlint:disable opening_brace
        if let info, !info.isFolder, let parentID = info.parents?.first,
           let name = try? decryptName(of: info)
        {
            // swiftlint:enable opening_brace
            let siblings = await namedChildren(ofFolderID: parentID)
            let companionNames = Set(LiteCopyName.companionNamesOfSource(
                sourceName: name,
                entries: siblings.map { LiteCopyName.FolderEntry(name: $0.name) }
            ))
            companions = siblings.filter { companionNames.contains($0.name) }.map(\.file)
        }
        _ = try await drive.trash(fileID: id)
        for companion in companions {
            _ = try? await drive.trash(fileID: companion.id)
        }
    }

    // MARK: - 내부 도우미

    /// 코어 `parentID`(루트면 `nil`)를 Drive 폴더 ID로 바꿉니다.
    private func driveFolderID(forParentID parentID: String?) async throws -> String {
        if let parentID {
            return parentID
        }
        return try await rootFolderID()
    }

    /// Drive 루트에서 보관함 폴더를 찾아 ID를 캐시합니다.
    private func rootFolderID() async throws -> String {
        if let cachedRootFolderID {
            return cachedRootFolderID
        }
        let matches = try await drive.listFiles(
            options: DriveListOptions(
                parentID: "root",
                nameEquals: vaultFolderName,
                mimeType: DriveFile.folderMimeType,
                trashed: false,
                pageSize: 1
            )
        ).files
        guard let root = matches.first else {
            throw VaultFileProviderError.vaultFolderNotFound
        }
        cachedRootFolderID = root.id
        return root.id
    }

    private func model(
        for file: DriveFile,
        parentID: String?
    ) throws -> VaultFileProviderItemModel {
        try VaultFileProviderItemModel(
            id: file.id,
            parentID: parentID,
            name: decryptName(of: file),
            isDirectory: file.isFolder,
            size: file.isFolder ? 0 : Self.plainSize(cipherSize: file.size ?? 0),
            modifiedAt: file.modifiedTime,
            contentTag: file.md5Checksum
        )
    }

    private func decryptName(of file: DriveFile) throws -> String {
        do {
            return try crypt.decryptName(file.name)
        } catch {
            throw VaultFileProviderError.undecryptableName
        }
    }

    /// 암호문 크기로 평문 크기를 계산합니다(헤더 32B + 청크당 태그 16B).
    static func plainSize(cipherSize: Int64) -> Int64 {
        let header = Int64(VaultCryptoModule.headerByteCount)
        guard cipherSize > header else { return 0 }
        let body = cipherSize - header
        let cipherChunk = Int64(VaultCryptoModule.cipherChunkByteCount)
        let plainChunk = Int64(VaultCryptoModule.plainChunkByteCount)
        let tag = cipherChunk - plainChunk
        let chunks = (body + cipherChunk - 1) / cipherChunk
        return max(body - tag * chunks, 0)
    }
}

// MARK: - 만들기·내용 바꾸기·내려받기

public extension VaultDriveFileProvider {
    func create(
        _ item: VaultFileProviderNewItem,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VaultFileProviderItemModel? {
        if let existing = try await child(named: item.name, of: item.parentID) {
            guard try await matches(item, existing: existing) else {
                throw VaultFileProviderError.nameCollision(existing: existing)
            }
            return existing
        }
        // 내용 없이 다시 등록하는 파일이 보관함에 없으면, 이미 지워진 파일입니다.
        if item.mayAlreadyExist, !item.isDirectory, item.contents == nil {
            return nil
        }
        let parentDriveID = try await driveFolderID(forParentID: item.parentID)
        let encryptedName = try crypt.encryptName(item.name)
        let created: DriveFile = if item.isDirectory {
            try await drive.createFolder(name: encryptedName, parentID: parentDriveID)
        } else {
            try await upload(item.contents, name: encryptedName, parentID: parentDriveID, progress: progress)
        }
        return try model(for: created, parentID: item.parentID)
    }

    /// 같은 Drive 파일의 내용을 바꾸고, 옛 내용은 휴지통에 사본으로 남깁니다.
    ///
    /// 새 파일로 올리면 식별자가 바뀌어 파일 앱이 열어 둔 문서를 놓칩니다. Drive는 마지막 조각까지
    /// 받아야 내용을 바꾸므로, 중간에 실패하면 옛 파일이 그대로 남습니다.
    func replaceContents(
        id: String,
        with contents: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VaultFileProviderItemModel {
        let current = try await drive.fileMetadata(id: id)
        guard !current.trashed, !current.isFolder, let parentDriveID = current.parents?.first else {
            throw DriveError.notFound
        }
        let uploaded = try await upload(
            contents,
            name: current.name,
            parentID: parentDriveID,
            replacing: id,
            progress: progress
        )
        let rootID = try await rootFolderID()
        return try model(for: uploaded, parentID: parentDriveID == rootID ? nil : parentDriveID)
    }

    func download(
        id: String,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VaultFileProviderItemModel {
        let model = try await item(id: id)
        guard !model.isDirectory, let cipherSize = try await drive.fileMetadata(id: id).size else {
            throw DriveError.notFound
        }
        let plainSize = Double(max(model.size, 1))
        try await EncryptedTransferPipeline.download(
            source: DriveChunkSource(client: drive, fileID: id, totalBytes: cipherSize),
            sink: LocalFileChunkSink(fileURL: destination),
            crypt: crypt,
            cipherSize: cipherSize,
            unitByteCount: FileProviderMemoryBudget.transferUnitBytes,
            progress: { progress(Double($0) / plainSize) }
        )
        return model
    }

    /// 폴더에서 같은 이름의 항목을 찾습니다. 데스크톱(Windows)처럼 대소문자는 구분하지 않습니다.
    private func child(
        named name: String,
        of parentID: String?,
        except id: String? = nil
    ) async throws -> VaultFileProviderItemModel? {
        let key = VaultNameValidator.nameKey(name)
        return try await allChildren(of: parentID).first {
            $0.id != id && VaultNameValidator.nameKey($0.name) == key
        }
    }

    /// 만들려는 항목이 이미 보관함에 있는 그 항목인지 봅니다(끊긴 요청을 다시 보내거나 다시 등록할 때).
    private func matches(
        _ item: VaultFileProviderNewItem,
        existing: VaultFileProviderItemModel
    ) async throws -> Bool {
        guard item.isDirectory == existing.isDirectory else {
            return false
        }
        guard !item.isDirectory, let contents = item.contents else {
            return item.mayAlreadyExist
        }
        guard try LocalFileChunkSource(fileURL: contents).totalBytes == existing.size else {
            return false
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: copy) }
        _ = try await download(id: existing.id, to: copy, progress: { _ in })
        return FileManager.default.contentsEqual(atPath: contents.path, andPath: copy.path)
    }

    private func upload(
        _ contents: URL?,
        name: String,
        parentID: String,
        replacing existingID: String? = nil,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> DriveFile {
        let source: any TransferChunkSource = if let contents {
            try LocalFileChunkSource(fileURL: contents)
        } else {
            MemoryChunkSource(data: Data())
        }
        let totalBytes = Int64(VaultCrypt.cipherSize(plainSize: Int(source.totalBytes)))
        let driveSink = DriveResumableChunkSink(
            client: drive,
            name: name,
            parentID: parentID,
            totalBytes: totalBytes,
            existingFileID: existingID
        )
        let sink: any TransferChunkSink = if let existingID {
            KeepingOldContentsSink(
                sink: driveSink,
                totalBytes: totalBytes,
                drive: drive,
                fileID: existingID,
                name: name,
                parentID: parentID
            )
        } else {
            driveSink
        }
        let plainSize = Double(max(source.totalBytes, 1))
        try await EncryptedTransferPipeline.upload(
            source: source,
            sink: sink,
            crypt: crypt,
            unitByteCount: FileProviderMemoryBudget.transferUnitBytes,
            progress: { progress(Double($0) / plainSize) }
        )
        guard let file = await driveSink.completedFile else {
            throw TransferPipelineError.incompleteTransfer
        }
        return file
    }
}

/// 내용을 확정하는 마지막 조각을 보내기 직전에, 옛 내용의 사본을 휴지통에 남깁니다.
private struct KeepingOldContentsSink: TransferChunkSink {
    let sink: DriveResumableChunkSink
    let totalBytes: Int64
    let drive: DriveClient
    let fileID: String
    let name: String
    let parentID: String

    func write(offset: Int64, data: Data) async throws {
        if offset + Int64(data.count) >= totalBytes {
            let copy = try await drive.copyFile(fileID: fileID, name: name, parentID: parentID)
            _ = try await drive.trash(fileID: copy.id)
        }
        try await sink.write(offset: offset, data: data)
    }

    func finish() async throws {
        try await sink.finish()
    }
}

// MARK: - 공유 시트에서 바로 올리기

public extension VaultDriveFileProvider {
    /// 보관함 안 폴더 경로("사진/2026", 루트는 "" 또는 "/")의 Drive 폴더 ID입니다. 없으면 `nil`입니다.
    func folderID(path: String) async throws -> String? {
        var current = try await rootFolderID()
        for segment in VaultPath.segments(of: path) {
            let encryptedName = try crypt.encryptName(segment)
            let matches = try await drive.listAllFiles(options: DriveListOptions(
                parentID: current,
                nameEquals: encryptedName,
                mimeType: DriveFile.folderMimeType,
                trashed: false
            ))
            if let exact = matches.first(where: { $0.isFolder && $0.name == encryptedName }) {
                current = exact.id
                continue
            }
            // 암호화한 이름으로는 대소문자만 다른 폴더를 찾지 못하므로 목록에서 비교합니다.
            let key = VaultNameValidator.nameKey(segment)
            guard let folder = try await allChildren(of: current).first(where: {
                $0.isDirectory && VaultNameValidator.nameKey($0.name) == key
            }) else {
                return nil
            }
            current = folder.id
        }
        return current
    }

    /// 폴더의 해독되는 모든 직속 이름입니다. 충돌 검사에 쓰므로 경량 사본도 넣습니다.
    func names(inFolderID folderID: String) async throws -> [String] {
        try await drive.listAllFiles(options: DriveListOptions(parentID: folderID, trashed: false))
            .compactMap { try? crypt.decryptName($0.name) }
    }

    /// 이름이 겹치지 않는다고 이미 확인한 새 파일을 올립니다.
    func uploadNew(
        _ contents: URL,
        name: String,
        folderID: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        _ = try await upload(contents, name: crypt.encryptName(name), parentID: folderID, progress: progress)
    }
}

// MARK: - 바뀐 내용

public extension VaultDriveFileProvider {
    func changesToken() async throws -> String {
        try await drive.changesStartPageToken()
    }

    func changes(after token: String) async throws -> VaultFileProviderChanges {
        let response: DriveChangesResponse
        do {
            response = try await drive.listChanges(
                pageToken: token,
                pageSize: FileProviderMemoryBudget.maxEnumerationPageSize
            )
        } catch let error as DriveError where VaultIndexSynchronizer.isExpiredToken(error) {
            throw VaultFileProviderError.changesExpired
        }
        guard let nextToken = response.nextPageToken ?? response.newStartPageToken else {
            throw DriveError.invalidResponse
        }
        let rootID = try await rootFolderID()
        var parentIDs: [String: String] = [:]
        let hidden = hiddenIDs()
        var result = VaultFileProviderChanges(nextToken: nextToken, hasMore: response.nextPageToken != nil)
        // 숨기기는 Drive의 변경 목록에 없으므로 매번 함께 알립니다. 이미 없는 항목이면 시스템이 무시합니다.
        result.deletedIDs = hidden.sorted()
        for change in response.changes {
            guard let id = change.fileId ?? change.file?.id, id != rootID, !hidden.contains(id) else {
                continue
            }
            // 변경 목록은 Drive 전체의 것이라 보관함 밖의 항목은 없는 것으로 알립니다.
            guard !change.removed, let file = change.file, !file.trashed,
                  let parentID = file.parents?.first,
                  let item = try? model(for: file, parentID: parentID == rootID ? nil : parentID),
                  !LiteCopyName.isCompanionName(item.name),
                  try await isInVault(folderID: parentID, rootID: rootID, hidden: hidden, parentIDs: &parentIDs)
            else {
                result.deletedIDs.append(id)
                continue
            }
            result.updated.append(item)
        }
        return result
    }

    /// 폴더가 보관함 폴더 아래에 있고 숨긴 폴더 안이 아닌지 위로 따라가며 봅니다. 찾은 상위 폴더는 `parentIDs`에 기억합니다.
    private func isInVault(
        folderID: String,
        rootID: String,
        hidden: Set<String>,
        parentIDs: inout [String: String]
    ) async throws -> Bool {
        var current = folderID
        while current != rootID {
            guard !hidden.contains(current) else {
                return false
            }
            if parentIDs[current] == nil {
                parentIDs[current] = try await parentFolderID(of: current) ?? ""
            }
            guard let next = parentIDs[current], !next.isEmpty else {
                return false
            }
            current = next
        }
        return true
    }

    private func parentFolderID(of folderID: String) async throws -> String? {
        do {
            return try await drive.fileMetadata(id: folderID, fields: "id,parents").parents?.first
        } catch DriveError.notFound {
            return nil
        }
    }
}

// MARK: - 경량 사본 동반 정리

extension VaultDriveFileProvider {
    /// 폴더의 직속 항목과 해독한 이름을 함께 가져옵니다.
    private func namedChildren(ofFolderID folderID: String) async -> [(file: DriveFile, name: String)] {
        let files = await (try? drive.listAllFiles(
            options: DriveListOptions(parentID: folderID, trashed: false)
        )) ?? []
        return files.compactMap { file in
            guard let name = try? crypt.decryptName(file.name) else {
                return nil
            }
            return (file, name)
        }
    }

    private func moveCompanions(
        oldSourceName: String,
        newSourceName: String,
        siblings: [(file: DriveFile, name: String)],
        oldParentID: String?,
        targetParentID: String
    ) async {
        let pairs = LiteCopyName.renameCompanionPairs(
            oldSourceName: oldSourceName,
            newSourceName: newSourceName,
            entries: siblings.map { LiteCopyName.FolderEntry(name: $0.name) }
        )
        for pair in pairs where pair.fromName != pair.toName || oldParentID != targetParentID {
            guard let companion = siblings.first(where: { $0.name == pair.fromName })?.file else {
                continue
            }
            let changesFolder = oldParentID != targetParentID
            do {
                let encryptedCompanionName: String? = if pair.toName == pair.fromName {
                    nil
                } else {
                    try crypt.encryptName(pair.toName.precomposedStringWithCanonicalMapping)
                }
                _ = try await drive.updateMetadata(
                    fileID: companion.id,
                    name: encryptedCompanionName,
                    addParents: changesFolder ? [targetParentID] : [],
                    removeParents: changesFolder ? (oldParentID.map { [$0] } ?? []) : []
                )
            } catch {
                // 사본 정리 실패는 본 이동을 막지 않습니다.
            }
        }
    }
}
