import DriveClient
import Foundation
import VaultCrypto

/// 멈춘 업로드를 이어 올리는 데 필요한 값입니다. 올릴 사본 옆에 파일로 둡니다.
///
/// 세션 주소는 자격 증명 역할을 하므로 화면이나 로그에 남기지 마세요.
struct UploadResumeState: Codable, Sendable {
    /// 하나라도 다르면 이어 올리지 않고 새 nonce로 처음부터 올립니다.
    struct Target: Codable, Equatable, Sendable {
        var encryptedName: String
        var parentID: String?
        var replacedFileID: String?
        var byteCount: Int64
        var modifiedAt: Date
    }

    var target: Target
    var session: DriveResumableUploadSession
    /// nonce가 든 32바이트 파일 헤더입니다.
    var header: Data

    static func fileURL(forCopy copyURL: URL) -> URL {
        copyURL.appendingPathExtension("resume")
    }
}

extension VaultTransferExecutor {
    /// 저장해 둔 세션이 살아 있으면 그대로 잇고, 아니면 새 nonce로 새 세션을 엽니다.
    ///
    /// 이어 올릴 때도 파일을 처음부터 같은 nonce로 암호화해 서버가 받은 만큼만 건너뜁니다.
    /// 그래야 끝에 파일 전체의 체크섬을 비교할 수 있습니다.
    func openUpload(
        _ target: UploadResumeState.Target,
        cipherTotal: Int64,
        stateURL: URL?
    ) async throws -> (state: UploadResumeState, received: DriveUploadChunkResult) {
        if let stateURL, let saved = Self.savedState(at: stateURL), saved.target == target {
            do {
                return try await (saved, client.queryUploadStatus(session: saved.session))
            } catch let error as DriveError where !Self.canResume(after: error) {
                // 세션이 만료됐습니다. 아래에서 처음부터 다시 올립니다.
            }
        }
        let state = try await UploadResumeState(
            target: target,
            session: client.beginResumableUpload(
                name: target.encryptedName,
                parentID: target.parentID,
                totalSize: cipherTotal,
                existingFileID: target.replacedFileID
            ),
            header: VaultStreamEncryptor(keys: crypt.keys).header
        )
        if let stateURL {
            // 저장하지 못해도 올리기는 됩니다. 멈추면 처음부터 다시 올릴 뿐입니다.
            try? JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
        }
        return (state, .incomplete(receivedBytes: 0))
    }

    /// 멈췄거나 잠깐 끊긴 것이면 세션을 남겨 이어 올립니다. 그 밖의 오류는 처음부터 다시 올립니다.
    static func canResume(after error: Error) -> Bool {
        if Task.isCancelled || error is CancellationError {
            return true
        }
        guard let driveError = error as? DriveError else {
            return false
        }
        return driveError.isRetryable || driveError == .unauthorized
    }

    /// 서버가 온전히 받은 블록까지의 평문 크기입니다.
    static func receivedPlainBytes(_ received: DriveUploadChunkResult, plainTotal: Int64) -> Int64 {
        guard case let .incomplete(receivedBytes) = received else {
            return plainTotal
        }
        let blocks = max(0, receivedBytes - Int64(VaultCryptoModule.headerByteCount))
            / Int64(VaultCryptoModule.cipherChunkByteCount)
        return min(plainTotal, blocks * Int64(VaultCryptoModule.plainChunkByteCount))
    }

    private static func savedState(at url: URL) -> UploadResumeState? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(UploadResumeState.self, from: data)
    }
}
