import DriveClient
import Foundation
import VaultCrypto

/// rclone crypt 형식으로 암호화하며 전송하는 파이프라인입니다.
///
/// 업로드는 64KiB 평문 청크를 암호화해 정한 단위(마지막 제외)로 모아 보내고,
/// 다운로드는 암호 청크를 여러 개씩 받아 순차 복호화합니다.
/// `progress`는 실제로 보내거나 저장한 뒤에 부르는 평문 기준 누적 바이트입니다.
public enum EncryptedTransferPipeline {
    /// 평문 원본을 암호화해 대상에 씁니다.
    ///
    /// - Parameters:
    ///   - existingHeader: 재개 시 처음 업로드에서 쓴 32바이트 헤더입니다. 같은 원본에만 다시 쓰세요.
    ///   - resumePlainOffset: 이미 보낸 평문 바이트 수입니다. 64KiB 경계여야 하고
    ///     0보다 크면 `existingHeader`가 필수입니다. 헤더는 다시 쓰지 않습니다.
    ///   - receivedPlainBytes: 대상이 이미 받아 다시 보내지 않을 평문 크기입니다. 진행률은 여기서
    ///     시작하고, 그 구간은 속도 제한 없이 다시 암호화만 합니다.
    ///   - unitByteCount: 한 번에 보낼 바이트 수입니다. Drive가 요구하는 256KiB의 배수여야 합니다.
    public static func upload(
        source: any TransferChunkSource,
        sink: any TransferChunkSink,
        crypt: VaultCrypt,
        existingHeader: Data? = nil,
        resumePlainOffset: Int64 = 0,
        receivedPlainBytes: Int64 = 0,
        unitByteCount: Int = 256 * 1_024,
        rateGate: TransferRateLimitGate? = nil,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        let plainTotal = source.totalBytes
        let plainChunk = Int64(VaultCryptoModule.plainChunkByteCount)
        guard resumePlainOffset >= 0, resumePlainOffset <= plainTotal else {
            throw TransferPipelineError.invalidOffset
        }
        guard resumePlainOffset % plainChunk == 0 else {
            throw TransferPipelineError.resumeOffsetNotAligned
        }
        var encryptor = try makeEncryptor(
            crypt: crypt,
            existingHeader: existingHeader,
            resumePlainOffset: resumePlainOffset
        )
        var cipherOffset = resumePlainOffset == 0
            ? Int64(0)
            : Int64(VaultCryptoModule.headerByteCount)
            + (resumePlainOffset / plainChunk) * Int64(VaultCryptoModule.cipherChunkByteCount)
        var buffer = resumePlainOffset == 0 ? encryptor.header : Data()
        var plainOffset = resumePlainOffset
        await progress(max(plainOffset, receivedPlainBytes))
        while plainOffset < plainTotal {
            try Task.checkCancellation()
            let length = Int(min(plainChunk, plainTotal - plainOffset))
            if let rateGate, plainOffset >= receivedPlainBytes {
                await rateGate.acquire(bytes: length)
            }
            let plain = try await readExact(source: source, offset: plainOffset, length: length)
            guard plain.count == length else {
                throw TransferPipelineError.incompleteTransfer
            }
            buffer += try encryptor.encryptChunk(plain)
            plainOffset += Int64(length)
            if buffer.count >= unitByteCount {
                cipherOffset = try await flushFullUnits(
                    of: unitByteCount,
                    buffer: &buffer,
                    sink: sink,
                    cipherOffset: cipherOffset
                )
                await progress(max(plainOffset, receivedPlainBytes))
            }
        }
        if !buffer.isEmpty {
            try await sink.write(offset: cipherOffset, data: buffer)
            await progress(plainOffset)
        }
        try await sink.finish()
    }

    /// 암호문 원본을 복호화해 대상에 씁니다.
    ///
    /// - Parameters:
    ///   - cipherSize: 헤더를 포함한 전체 암호문 바이트 수입니다.
    ///   - resumePlainOffset: 이미 받은 평문 바이트 수입니다. 임의값을 허용하며
    ///     블록 경계로 내려 읽고 앞부분을 버립니다.
    ///   - unitByteCount: 한 번에 받을 바이트 수입니다. 암호 청크 단위로 내려 맞춥니다.
    public static func download(
        source: any TransferChunkSource,
        sink: any TransferChunkSink,
        crypt: VaultCrypt,
        cipherSize: Int64,
        resumePlainOffset: Int64 = 0,
        unitByteCount: Int = TransferPerfLevel.normal.chunkByteCount,
        rateGate: TransferRateLimitGate? = nil,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        let plainTotal = try Int64(VaultCrypt.plainSize(cipherSize: Int(cipherSize)))
        guard resumePlainOffset >= 0, resumePlainOffset <= plainTotal else {
            throw TransferPipelineError.invalidOffset
        }
        let header = try await readHeader(source: source)
        let plainChunk = Int64(VaultCryptoModule.plainChunkByteCount)
        let firstBlock = resumePlainOffset / plainChunk
        var decryptor = try VaultStreamDecryptor(
            keys: crypt.keys,
            header: header,
            startingBlockIndex: Int(firstBlock)
        )
        var cipherOffset = Int64(VaultCryptoModule.headerByteCount)
            + firstBlock * Int64(VaultCryptoModule.cipherChunkByteCount)
        var plainOffset = resumePlainOffset
        var dropCount = Int(resumePlainOffset % plainChunk)
        let blockCount = max(1, unitByteCount / VaultCryptoModule.cipherChunkByteCount)
        let unit = Int64(blockCount * VaultCryptoModule.cipherChunkByteCount)
        await progress(plainOffset)
        while cipherOffset < cipherSize {
            try Task.checkCancellation()
            let length = Int(min(unit, cipherSize - cipherOffset))
            let cipher = try await readExact(source: source, offset: cipherOffset, length: length)
            guard cipher.count == length else {
                throw TransferPipelineError.incompleteTransfer
            }
            try Task.checkCancellation()
            var plain = try decryptBlocks(cipher, with: &decryptor)
            cipherOffset += Int64(length)
            if dropCount > 0 {
                plain = plain.subdata(in: dropCount ..< plain.count)
                dropCount = 0
            }
            if let rateGate {
                await rateGate.acquire(bytes: plain.count)
            }
            if !plain.isEmpty {
                try await sink.write(offset: plainOffset, data: plain)
                plainOffset += Int64(plain.count)
            }
            await progress(plainOffset)
        }
        guard plainOffset == plainTotal else {
            throw TransferPipelineError.incompleteTransfer
        }
        try await sink.finish()
    }

    private static func makeEncryptor(
        crypt: VaultCrypt,
        existingHeader: Data?,
        resumePlainOffset: Int64
    ) throws -> VaultStreamEncryptor {
        guard resumePlainOffset > 0 || existingHeader != nil else {
            return try VaultStreamEncryptor(keys: crypt.keys)
        }
        guard let existingHeader, existingHeader.count == VaultCryptoModule.headerByteCount else {
            throw TransferPipelineError.invalidOffset
        }
        return try VaultStreamEncryptor(
            keys: crypt.keys,
            existingHeader: existingHeader,
            startingBlockIndex: Int(resumePlainOffset) / VaultCryptoModule.plainChunkByteCount
        )
    }

    private static func readHeader(source: any TransferChunkSource) async throws -> Data {
        let header = try await readExact(source: source, offset: 0, length: VaultCryptoModule.headerByteCount)
        guard header.count == VaultCryptoModule.headerByteCount else {
            throw TransferPipelineError.incompleteTransfer
        }
        return header
    }

    private static func decryptBlocks(_ cipher: Data, with decryptor: inout VaultStreamDecryptor) throws -> Data {
        var plain = Data()
        for start in stride(from: 0, to: cipher.count, by: VaultCryptoModule.cipherChunkByteCount) {
            let end = min(start + VaultCryptoModule.cipherChunkByteCount, cipher.count)
            plain += try decryptor.decryptChunk(cipher.subdata(in: start ..< end))
        }
        return plain
    }

    /// 버퍼에서 단위가 찬 만큼만 대상에 씁니다.
    private static func flushFullUnits(
        of unitByteCount: Int,
        buffer: inout Data,
        sink: any TransferChunkSink,
        cipherOffset: Int64
    ) async throws -> Int64 {
        var offset = cipherOffset
        while buffer.count >= unitByteCount {
            // Data.removeFirst 뒤에는 startIndex가 0이 아니므로 prefix/dropFirst로 자릅니다.
            let unit = Data(buffer.prefix(unitByteCount))
            try await sink.write(offset: offset, data: unit)
            offset += Int64(unitByteCount)
            buffer = Data(buffer.dropFirst(unitByteCount))
        }
        return offset
    }

    /// 원본에서 정확히 `length`바이트를 읽습니다. 짧게 오면 이어서 읽습니다.
    private static func readExact(
        source: any TransferChunkSource,
        offset: Int64,
        length: Int
    ) async throws -> Data {
        var data = Data()
        while data.count < length {
            let chunk = try await source.read(offset: offset + Int64(data.count), length: length - data.count)
            if chunk.isEmpty {
                break
            }
            data += chunk
        }
        return data
    }
}

/// Drive와 로컬 파일 사이에서 실제로 전송하는 실행기입니다.
///
/// 업로드 폴더는 암호화 이름으로 Drive 폴더를 만들고, 파일은 암호화 파이프라인으로 올립니다.
/// 다운로드 폴더는 로컬 폴더를 만들고, 파일은 복호화하며 `transferredBytes`부터 이어받습니다.
/// `DriveError`는 `TransferFailure`로 변환해 던집니다.
public struct VaultTransferExecutor: TransferExecuting {
    public let client: DriveClient
    public let crypt: VaultCrypt
    /// 올릴 파일의 사본을 두는 폴더입니다. 상대 경로인 원본은 여기서 찾고, 다 올리면 지웁니다.
    private let uploadStagingDirectory: URL?

    public init(
        client: DriveClient,
        crypt: VaultCrypt,
        uploadStagingDirectory: URL? = nil
    ) {
        self.client = client
        self.crypt = crypt
        self.uploadStagingDirectory = uploadStagingDirectory
    }

    public func transfer(
        item: TransferItem,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        try await transfer(item: item, pace: TransferPace(), progress: progress)
    }

    public func transfer(
        item: TransferItem,
        pace: TransferPace,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        do {
            switch item.direction {
            case .upload:
                try await upload(item: item, pace: pace, progress: progress)
            case .download:
                try await download(item: item, pace: pace, progress: progress)
            }
        } catch let failure as TransferFailure {
            throw failure
        } catch let driveError as DriveError {
            throw TransferFailure(driveError: driveError)
        } catch is CancellationError {
            throw CancellationError()
        } catch let pipelineError as TransferPipelineError {
            throw TransferFailure.fatal(message: pipelineError.errorDescription ?? "전송에 실패했습니다.")
        } catch let cryptoError as VaultCryptoError {
            throw TransferFailure.fatal(message: cryptoError.errorDescription ?? "암복호화에 실패했습니다.")
        } catch {
            // 파일 시스템 오류 등은 경로가 섞일 수 있어 일반 메시지로 바꿉니다.
            throw TransferFailure.fatal(message: "전송 중 문제가 발생했습니다. 다시 시도해 주세요.")
        }
    }

    private func upload(
        item: TransferItem,
        pace: TransferPace,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        let encryptedName = try crypt.encryptName(item.name)
        if item.isDirectory {
            _ = try await client.createFolder(name: encryptedName, parentID: item.destinationParentID)
            await progress(item.totalBytes)
            return
        }
        // 앱을 업데이트하면 절대 경로가 바뀌므로 사본은 상대 경로로 기록합니다.
        let stagedURL = item.sourceReference.hasPrefix("/")
            ? nil
            : uploadStagingDirectory?.appendingPathComponent(item.sourceReference)
        if try await isAlreadyUploaded(item: item, encryptedName: encryptedName) {
            removeStagedCopy(stagedURL)
            await progress(item.totalBytes)
            return
        }
        try await uploadFile(item: item, encryptedName: encryptedName, stagedURL: stagedURL, pace: pace, progress: progress)
        removeStagedCopy(stagedURL)
    }

    private func uploadFile(
        item: TransferItem,
        encryptedName: String,
        stagedURL: URL?,
        pace: TransferPace,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        let source = try LocalFileChunkSource(
            fileURL: stagedURL ?? URL(fileURLWithPath: item.sourceReference)
        )
        let cipherTotal = Int64(VaultCrypt.cipherSize(plainSize: Int(source.totalBytes)))
        let replaceTarget = item.resolvedConflictPolicy == .replace && !item.destinationReference.isEmpty
            ? item.destinationReference
            : nil
        let attributes = try FileManager.default.attributesOfItem(atPath: source.fileURL.path)
        let target = UploadResumeState.Target(
            encryptedName: encryptedName,
            parentID: item.destinationParentID,
            replacedFileID: replaceTarget,
            byteCount: source.totalBytes,
            // 수정 시각을 모르면 바뀌었는지 알 수 없으므로 다음에 이어 올리지 않게 합니다.
            modifiedAt: attributes[.modificationDate] as? Date ?? Date()
        )
        // 사용자가 바꿀 수 있는 원본은 이어 올리지 않습니다. 앱 안의 사본은 바뀌지 않습니다.
        let stateURL = stagedURL.map(UploadResumeState.fileURL(forCopy:))
        let (state, received) = try await openUpload(target, cipherTotal: cipherTotal, stateURL: stateURL)
        let sink = DriveResumableChunkSink(
            client: client,
            name: encryptedName,
            parentID: item.destinationParentID,
            totalBytes: cipherTotal,
            existingFileID: replaceTarget,
            session: state.session,
            received: received
        )
        do {
            try await EncryptedTransferPipeline.upload(
                source: source,
                sink: sink,
                crypt: crypt,
                existingHeader: state.header,
                receivedPlainBytes: Self.receivedPlainBytes(received, plainTotal: source.totalBytes),
                unitByteCount: pace.chunkByteCount,
                rateGate: pace.rateGate,
                progress: progress
            )
        } catch {
            if let stateURL, !Self.canResume(after: error) {
                try? FileManager.default.removeItem(at: stateURL)
            }
            throw error
        }
    }

    /// 다 올라갔는데 응답만 못 받고 끊긴 경우를 찾아 같은 파일이 두 번 올라가지 않게 합니다.
    private func isAlreadyUploaded(item: TransferItem, encryptedName: String) async throws -> Bool {
        guard item.attemptCount > 1 || item.transferredBytes > 0,
              item.resolvedConflictPolicy != .replace,
              let parentID = item.destinationParentID
        else {
            return false
        }
        let cipherTotal = Int64(VaultCrypt.cipherSize(plainSize: Int(item.totalBytes)))
        let files = try await client.listAllFiles(
            options: DriveListOptions(parentID: parentID, nameEquals: encryptedName, trashed: false)
        )
        return files.contains { file in
            // 큐에 넣기 전부터 있던 파일은 우리가 올린 것이 아닙니다(시계 오차 10분 허용).
            file.name == encryptedName && file.size == cipherTotal
                && (file.createdTime ?? .distantPast) > item.createdAt.addingTimeInterval(-600)
        }
    }

    private func removeStagedCopy(_ url: URL?) {
        if let url {
            try? FileManager.default.removeItem(at: UploadResumeState.fileURL(forCopy: url))
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func download(
        item: TransferItem,
        pace: TransferPace,
        progress: @escaping @Sendable (Int64) async -> Void
    ) async throws {
        let destinationURL = URL(fileURLWithPath: item.destinationReference)
        if item.isDirectory {
            try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
            await progress(item.totalBytes)
            return
        }
        let cipherBytes = try await resolveCipherBytes(item: item)
        let resumeOffset = resumableOffset(item: item, destinationURL: destinationURL)
        let source = DriveChunkSource(client: client, fileID: item.sourceReference, totalBytes: cipherBytes)
        let sink = try LocalFileChunkSink(fileURL: destinationURL, resume: resumeOffset > 0)
        try await EncryptedTransferPipeline.download(
            source: source,
            sink: sink,
            crypt: crypt,
            cipherSize: cipherBytes,
            resumePlainOffset: resumeOffset,
            unitByteCount: pace.chunkByteCount,
            rateGate: pace.rateGate,
            progress: progress
        )
    }

    private func resolveCipherBytes(item: TransferItem) async throws -> Int64 {
        if let cipherBytes = item.cipherBytes {
            return cipherBytes
        }
        let metadata = try await client.fileMetadata(id: item.sourceReference)
        guard let size = metadata.size else {
            throw TransferFailure.fatal(message: "파일 크기를 확인할 수 없습니다.")
        }
        return size
    }

    /// 로컬 파일이 실제로 그만큼 받아져 있을 때만 이어받습니다.
    private func resumableOffset(item: TransferItem, destinationURL: URL) -> Int64 {
        guard item.transferredBytes > 0 else {
            return 0
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
        let existingSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        return existingSize >= item.transferredBytes ? item.transferredBytes : 0
    }
}
