import Foundation
import VaultCrypto

/// 복호화 백업 파일 하나의 충돌 해결·임시 파일 쓰기를 담당합니다.
struct DecryptedBackupFileWriter: Sendable {
    private let crypt: VaultCrypt
    private let sourceProvider: any DecryptedBackupCipherSourceProviding

    init(
        crypt: VaultCrypt,
        sourceProvider: any DecryptedBackupCipherSourceProviding
    ) {
        self.crypt = crypt
        self.sourceProvider = sourceProvider
    }

    /// 충돌 정책에 따라 최종 상대 경로를 정합니다. 건너뛰면 `nil`입니다.
    func resolvedDestinationPath(
        entry: DecryptedBackupEntry,
        destination: URL,
        policy: TransferConflictPolicy,
        state: DecryptedBackupRunState
    ) -> String? {
        let candidate = Self.destinationURL(destination: destination, relativePath: entry.relativePath)
        let exists = FileManager.default.fileExists(atPath: candidate.path)
        switch policy {
        case .replace:
            return entry.relativePath
        case .skip:
            return exists ? nil : entry.relativePath
        case .keepBoth:
            guard exists || state.reservedPathKeys.contains(Self.pathKey(entry.relativePath)) else {
                return entry.relativePath
            }
            return Self.uniqueRelativePath(
                for: entry.relativePath,
                destination: destination,
                reservedPathKeys: state.reservedPathKeys
            )
        }
    }

    static func uniqueRelativePath(
        for relativePath: String,
        destination: URL,
        reservedPathKeys: Set<String>
    ) -> String {
        let components = relativePath.split(separator: "/").map(String.init)
        let parent = components.dropLast().joined(separator: "/")
        let name = components.last ?? relativePath
        let nameURL = URL(fileURLWithPath: name)
        let ext = nameURL.pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var counter = 2
        while true {
            let candidateName = ext.isEmpty
                ? "\(stem) (\(counter))"
                : "\(stem) (\(counter)).\(ext)"
            let candidate = parent.isEmpty ? candidateName : parent + "/" + candidateName
            let url = Self.destinationURL(destination: destination, relativePath: candidate)
            let isFree = !FileManager.default.fileExists(atPath: url.path)
                && !reservedPathKeys.contains(Self.pathKey(candidate))
            if isFree {
                return candidate
            }
            counter += 1
        }
    }

    func writeDecryptedFile(
        entry: DecryptedBackupEntry,
        destination: URL,
        finalRelativePath: String,
        state: DecryptedBackupRunState,
        progress: @escaping @Sendable (DecryptedBackupProgress) async -> Void
    ) async throws {
        let cipher = try await sourceProvider.cipherSource(for: entry)
        let finalURL = Self.destinationURL(destination: destination, relativePath: finalRelativePath)
        let directoryURL = finalURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let temporaryURL = directoryURL.appendingPathComponent(
            ".cloudvault-backup-\(UUID().uuidString).partial"
        )
        do {
            let sink = try LocalFileChunkSink(fileURL: temporaryURL)
            let completedBefore = state.completedBytes
            let totalBytes = state.plan.totalPlainBytes
            let totalFiles = state.plan.fileCount
            let completedFiles = state.completedFileCount
            try await EncryptedTransferPipeline.download(
                source: cipher.source,
                sink: sink,
                crypt: crypt,
                cipherSize: cipher.cipherBytes
            ) { fileBytes in
                await progress(
                    DecryptedBackupProgress(
                        completedFileCount: completedFiles,
                        totalFileCount: totalFiles,
                        completedBytes: completedBefore + min(fileBytes, entry.plainBytes),
                        totalBytes: totalBytes,
                        currentRelativePath: entry.relativePath
                    )
                )
            }
            try moveIntoPlace(temporaryURL: temporaryURL, finalURL: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
        if let modifiedAt = entry.modifiedAt {
            try? FileManager.default.setAttributes(
                [.modificationDate: modifiedAt],
                ofItemAtPath: finalURL.path
            )
        }
    }

    private func moveIntoPlace(temporaryURL: URL, finalURL: URL) throws {
        if FileManager.default.fileExists(atPath: finalURL.path) {
            try FileManager.default.removeItem(at: finalURL)
        }
        try FileManager.default.moveItem(at: temporaryURL, to: finalURL)
    }

    static func destinationURL(destination: URL, relativePath: String) -> URL {
        relativePath.split(separator: "/").reduce(destination) { url, segment in
            url.appendingPathComponent(String(segment))
        }
    }

    static func pathKey(_ relativePath: String) -> String {
        VaultNameValidator.nameKey(relativePath)
    }
}
