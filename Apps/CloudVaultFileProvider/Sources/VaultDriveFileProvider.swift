import DriveClient
import Foundation
import VaultCore
import VaultCrypto

/// File Provider 제공자 오류입니다. Drive ID·암호명은 담지 않습니다.
enum VaultDriveFileProviderError: Error, LocalizedError {
    case vaultFolderNotFound
    case undecryptableName

    var errorDescription: String? {
        switch self {
        case .vaultFolderNotFound:
            "보관함 폴더를 찾지 못했어요. CloudVault 앱에서 보관함 연결을 확인해 주세요."
        case .undecryptableName:
            "보관함 항목 이름을 해석하지 못했어요. CloudVault 앱에서 확인해 주세요."
        }
    }
}

/// Google Drive 보관함을 코어 경계 `VaultFileProviding`으로 노출합니다.
///
/// 이름·내용 암복호화는 `VaultCrypt`(rclone crypt 호환), 원격 연산은
/// `DriveClient`에 맡깁니다. 항목 식별자는 Drive 파일 ID이며, 루트
/// (`parentID == nil`)는 Drive 안 보관함 폴더(`vault` 기본값)입니다.
/// 이름이 복호화되지 않는 항목은 보관함 항목이 아니라고 보고 열거에서
/// 제외합니다. 삭제는 영구 삭제가 아니라 휴지통 이동입니다.
actor VaultDriveFileProvider: VaultFileProviding {
    private let drive: DriveClient
    private let crypt: VaultCrypt
    private let vaultFolderName: String
    private var cachedRootFolderID: String?

    init(drive: DriveClient, crypt: VaultCrypt, vaultFolderName: String) {
        self.drive = drive
        self.crypt = crypt
        self.vaultFolderName = vaultFolderName
    }

    // MARK: - 열거·조회

    func children(of parentID: String?) async throws -> [VaultFileProviderItemModel] {
        let parentDriveID = try await driveFolderID(forParentID: parentID)
        let files = try await drive.listAllFiles(
            options: DriveListOptions(parentID: parentDriveID, trashed: false)
        )
        return files.compactMap { file in
            try? model(for: file, parentID: parentID)
        }
    }

    func item(id: String) async throws -> VaultFileProviderItemModel {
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
        let file = try await drive.fileMetadata(id: id)
        let parentDriveID = file.parents?.first
        return try model(
            for: file,
            parentID: parentDriveID == rootID ? nil : parentDriveID
        )
    }

    // MARK: - 다운로드·업로드

    func downloadData(id: String) async throws -> Data {
        let ciphertext = try await drive.download(fileID: id)
        return try crypt.decrypt(ciphertext)
    }

    func uploadData(
        _ data: Data,
        name: String,
        parentID: String?
    ) async throws -> VaultFileProviderItemModel {
        let parentDriveID = try await driveFolderID(forParentID: parentID)
        let encryptedName = try crypt.encryptName(
            name.precomposedStringWithCanonicalMapping
        )
        let ciphertext = try crypt.encrypt(data)
        // 같은 폴더에 같은 이름이 있으면 내용 교체로 취급합니다
        // (파일 앱에서 수정한 파일을 다시 올리는 경로입니다).
        let existing = try await drive.listFiles(
            options: DriveListOptions(
                parentID: parentDriveID,
                nameEquals: encryptedName,
                trashed: false,
                pageSize: 1
            )
        ).files.first { !$0.isFolder }
        let uploaded: DriveFile
        if let existing {
            uploaded = try await drive.uploadResumable(
                name: encryptedName,
                data: ciphertext,
                existingFileID: existing.id
            )
        } else {
            uploaded = try await drive.uploadResumable(
                name: encryptedName,
                parentID: parentDriveID,
                data: ciphertext
            )
        }
        return VaultFileProviderItemModel(
            id: uploaded.id,
            parentID: parentID,
            name: name.precomposedStringWithCanonicalMapping,
            isDirectory: false,
            size: Int64(data.count),
            modifiedAt: uploaded.modifiedTime
        )
    }

    // MARK: - 이동·이름변경·삭제

    func move(
        id: String,
        toParentID: String?,
        newName: String?
    ) async throws -> VaultFileProviderItemModel {
        let targetParentDriveID = try await driveFolderID(forParentID: toParentID)
        let current = try await drive.fileMetadata(id: id)
        let currentParents = current.parents ?? []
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
        let displayName: String
        if let newName {
            displayName = newName.precomposedStringWithCanonicalMapping
        } else {
            displayName = try decryptName(of: updated)
        }
        return VaultFileProviderItemModel(
            id: updated.id,
            parentID: toParentID,
            name: displayName,
            isDirectory: updated.isFolder,
            size: updated.isFolder ? 0 : Self.plainSize(cipherSize: updated.size ?? 0),
            modifiedAt: updated.modifiedTime
        )
    }

    func delete(id: String) async throws {
        _ = try await drive.trash(fileID: id)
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
            throw VaultDriveFileProviderError.vaultFolderNotFound
        }
        cachedRootFolderID = root.id
        return root.id
    }

    private func model(
        for file: DriveFile,
        parentID: String?
    ) throws -> VaultFileProviderItemModel {
        VaultFileProviderItemModel(
            id: file.id,
            parentID: parentID,
            name: try decryptName(of: file),
            isDirectory: file.isFolder,
            size: file.isFolder ? 0 : Self.plainSize(cipherSize: file.size ?? 0),
            modifiedAt: file.modifiedTime
        )
    }

    private func decryptName(of file: DriveFile) throws -> String {
        do {
            return try crypt.decryptName(file.name)
        } catch {
            throw VaultDriveFileProviderError.undecryptableName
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
