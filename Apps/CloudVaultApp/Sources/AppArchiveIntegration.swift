import Foundation
import VaultAppleAdapters
import VaultArchive
import VaultArchiveNative
import VaultCore
import VaultMedia
import VaultUI

/// 압축 풀기의 크기 한도입니다. 메모리는 크기와 상관없이 조금만 쓰므로, 내려받고
/// 올리는 시간과 기기 저장 공간을 기준으로 정했습니다.
enum ArchiveExtractLimits {
    /// 받을 압축 파일의 최대 크기입니다.
    static let archiveByteCount: Int64 = 1_024 * 1_024 * 1_024
    /// 푼 뒤의 최대 크기입니다.
    static let expandedByteCount: Int64 = 2 * 1_024 * 1_024 * 1_024
    /// 풀고 나서 남겨 둘 여유 공간입니다.
    static let freeSpaceMarginByteCount: Int64 = 200 * 1_024 * 1_024
}

/// 보관함의 압축 파일을 풀어 그 옆에 올리는 연결부입니다(이슈 #37).
///
/// 압축 파일을 임시 폴더로 받고, 파일을 하나씩 올릴 사본으로 푼 뒤 폴더를 만들고
/// 전송 큐에 넣습니다. 보관함에 있던 항목은 덮어쓰거나 지우지 않습니다.
///
/// 활동 로그에는 개수와 오류 영역/코드만 남깁니다.
@MainActor
extension AppServiceIntegration {
    func makeArchiveExtractActions(service: DriveVaultBrowserService) -> ArchiveExtractActions {
        let session = ArchiveExtractSession()
        return ArchiveExtractActions(
            maxExpandedBytes: ArchiveExtractLimits.expandedByteCount,
            loadEntries: { [weak self] item, encoding, progress in
                guard let self else { throw CancellationError() }
                do {
                    let archive = try await session.open(item, provider: mediaProvider(), progress: progress)
                    return try await archive.read(encoding: encoding).summaries
                } catch {
                    throw Self.archiveUserError(for: error, action: "압축 파일 읽기")
                }
            },
            passwordVault: ArchivePasswordVault(store: KeychainSecretStore()),
            unlock: { [weak self] item, password in
                guard let self else { throw CancellationError() }
                do {
                    return try await session.unlock(item, password: password, provider: mediaProvider())
                } catch {
                    throw Self.archiveUserError(for: error, action: "압축 비밀번호 확인")
                }
            },
            extract: { [weak self] request, progress in
                guard let self else { throw CancellationError() }
                do {
                    let box = await transferEngineBox()
                    // 남은 사본 정리가 지금 푸는 사본을 지우지 않게 먼저 끝내 둡니다.
                    try await box.prepare()
                    let archive = try await session.open(
                        request.item,
                        provider: mediaProvider(),
                        progress: progress
                    )
                    let count = try await Self.extractArchive(
                        archive,
                        request: request,
                        service: service,
                        box: box,
                        progress: progress
                    )
                    AppActivityLog.log(category: .transfer, message: "압축 풀어 올리기 시작 (파일 \(count)개)")
                    return count
                } catch {
                    throw Self.archiveUserError(for: error, action: "압축 풀기")
                }
            },
            close: { await session.close() }
        )
    }
}

// MARK: - 격리가 필요 없는 도우미

extension AppServiceIntegration {
    /// 목록 해석은 오래 걸릴 수 있어 메인 액터 밖에서 합니다.
    nonisolated static func archiveEntries(
        of archive: ArchiveFile,
        encoding: ArchiveNameEncoding
    ) async throws -> [ArchiveFile.Entry] {
        let choice: ArchiveNameEncodingChoice = switch encoding {
        case .auto: .auto
        case .cp949: .cp949
        case .shiftJIS: .shiftJIS
        case .utf8: .utf8
        }
        return try archive.entries(nameEncoding: choice)
    }

    /// 사본을 모두 푼 뒤에만 보관함에 폴더를 만들고 큐에 넣습니다. 올릴 파일 수를 돌려줍니다.
    nonisolated static func extractArchive(
        _ archive: ArchiveExtractSession.Opened,
        request: ArchiveExtractRequest,
        service: DriveVaultBrowserService,
        box: TransferEngineBox,
        progress: @escaping ArchiveExtractActions.ProgressHandler
    ) async throws -> Int {
        await progress(ArchiveExtractProgress(step: .extracting))
        let (entries, summaries) = try await archive.read(encoding: request.encoding)
        let folderPath = VaultPath.parent(of: request.item.path)
        let destination = try await service.uploadDestination(path: folderPath)
        let plan = try ArchiveExtractPlanner.plan(
            archiveName: request.item.name,
            entries: summaries,
            options: ArchiveExtractOptions(
                wrapMode: request.wrapMode,
                conflictPolicy: .keepBoth,
                maxExpandedBytes: ArchiveExtractLimits.expandedByteCount,
                availableBytes: availableTemporaryByteCount().map {
                    max(0, $0 - ArchiveExtractLimits.freeSpaceMarginByteCount)
                }
            ),
            existingNames: destination.names
        )
        let staging = AppSharedStorage.uploadStagingDirectory
        let files = try await archive.stage(entries, plan: plan, in: staging, progress: progress)
        do {
            let paths = plan.folderPaths
            let folderIDs = try await service.createFolders(
                paths,
                parentID: destination.id,
                parentPath: folderPath
            ) { count in
                let fraction = Double(count) / Double(paths.count)
                await progress(ArchiveExtractProgress(step: .creatingFolders, fraction: fraction))
            }
            let batch = try ArchiveExtractPlanner.makeUploadBatch(
                plan: plan,
                folderPath: folderPath,
                stagedFiles: files,
                folderIDs: folderIDs
            )
            try Task.checkCancellation()
            if !batch.items.isEmpty {
                try await box.enqueue(batch)
            }
            return batch.items.count
        } catch {
            StagedUploadFile.remove(files.values, in: staging)
            throw error
        }
    }

    /// 오류를 기록하고 화면에 보여 줄 문구로 바꿉니다. 문구에는 파일 이름이 들어갈 수
    /// 있어 로그에는 원래 오류의 영역과 코드만 남깁니다.
    nonisolated static func archiveUserError(for error: Error, action: String) -> Error {
        if error is CancellationError || Task.isCancelled || error as? NativeArchiveError == .cancelled {
            return CancellationError()
        }
        AppActivityLog.logFailure(category: .transfer, action: action, error: error)
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == CocoaError.Code.fileWriteOutOfSpace.rawValue {
            return ArchiveExtractUserError(message: "기기 저장 공간이 부족해서 압축을 풀 수 없어요.")
        }
        if let nativeError = error as? NativeArchiveError {
            return ArchiveExtractUserError(message: SevenZipFile.message(for: nativeError))
        }
        guard let archiveError = error as? ArchiveError else {
            return error is LocalizedError
                ? error
                : ArchiveExtractUserError(message: "압축을 풀지 못했어요. 연결을 확인하고 다시 시도해 주세요.")
        }
        return ArchiveExtractUserError(message: archiveMessage(for: archiveError))
    }

    private nonisolated static func archiveMessage(for error: ArchiveError) -> String {
        switch error {
        case let .unsupportedFormat(format):
            "\(format.displayName) 압축은 아직 풀 수 없어요. ZIP, 7Z, TAR, GZ, BZ2 압축만 풀 수 있어요."
        case .passwordRequired:
            "비밀번호가 필요한 압축 파일이에요. 화면을 닫고 다시 열어 비밀번호를 입력해 주세요."
        case .wrongPassword:
            "비밀번호가 다른 파일이 섞여 있어서 풀 수 없어요."
        case let .outputTooLarge(limitBytes) where Int64(limitBytes) < ArchiveExtractLimits.expandedByteCount:
            // 상한이 줄어든 것은 남은 저장 공간이 그보다 적었기 때문입니다.
            "기기 저장 공간이 부족해서 압축을 풀 수 없어요."
        case let .outputTooLarge(limitBytes):
            ArchiveExtractError.expandedSizeLimitExceeded(limitBytes: Int64(limitBytes)).koreanMessage
        case let .tooManyEntries(limit):
            "압축 파일 안에 항목이 \(limit)개보다 많아서 풀 수 없어요. 나눠서 압축한 뒤 다시 시도해 주세요."
        case .invalidNameEncoding:
            "고른 인코딩으로 파일 이름을 읽을 수 없어요. 다른 인코딩을 골라 주세요."
        case .unsupportedCompressionMethod, .unsupportedFeature:
            "아직 지원하지 않는 방식으로 만든 압축 파일이라 풀 수 없어요."
        case .corrupt, .truncated, .crcMismatch:
            "압축 파일이 손상됐거나 분할된 파일의 일부라서 풀 수 없어요."
        default:
            "압축을 풀지 못했어요. 압축 파일을 확인해 주세요."
        }
    }

    /// 받아 둔 압축 파일을 두는 폴더입니다. 한 번에 하나만 둡니다.
    nonisolated static func archiveRootDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudVaultArchive", isDirectory: true)
    }

    nonisolated static func removeArchiveFiles() {
        try? FileManager.default.removeItem(at: archiveRootDirectory())
    }
}

extension ArchiveExtractSession.Opened {
    /// 항목 목록입니다. `entries`는 기본 엔진으로 풀 때만 씁니다.
    func read(
        encoding: ArchiveNameEncoding
    ) async throws -> (entries: [ArchiveFile.Entry], summaries: [ArchiveEntrySummary]) {
        switch content {
        case let .builtIn(file):
            let entries = try await AppServiceIntegration.archiveEntries(of: file, encoding: encoding)
            return (entries, entries.map(\.summary))
        case let .sevenZip(file):
            return try ([], file.entries(password: sevenZipPassword))
        }
    }

    /// 계획에 든 파일을 올릴 사본으로 만듭니다.
    func stage(
        _ entries: [ArchiveFile.Entry],
        plan: ArchiveExtractPlan,
        in directory: URL,
        progress: @escaping ArchiveExtractActions.ProgressHandler
    ) async throws -> [String: StagedUploadFile] {
        switch content {
        case let .builtIn(file):
            try await file.stage(entries, plan: plan, in: directory, password: password) { fraction in
                await progress(ArchiveExtractProgress(step: .extracting, fraction: fraction))
            }
        case let .sevenZip(file):
            try file.stage(plan: plan, in: directory, password: sevenZipPassword, progress: progress)
        }
    }
}

/// 미리보기와 풀기가 한 번 받은 압축 파일을 함께 쓰게 합니다.
actor ArchiveExtractSession {
    enum Content: Sendable {
        case builtIn(ArchiveFile)
        case sevenZip(SevenZipFile)
    }

    struct Opened: Sendable {
        var itemID: String
        var content: Content
        /// 비밀번호를 여러 개 시도할 때 목록을 매번 다시 읽지 않게 둡니다.
        var entries: [ArchiveFile.Entry]?
        var password: ArchivePassword?
        var sevenZipPassword: String?
    }

    private var opened: Opened?

    func open(
        _ item: VaultBrowserItem,
        provider: any MediaDataProvider,
        progress: @escaping ArchiveExtractActions.ProgressHandler
    ) async throws -> Opened {
        if let opened, opened.itemID == item.id {
            return opened
        }
        close()
        // 못 푸는 형식은 받기 전에 알립니다.
        let format = ArchiveFormatDetector.detectByExtension(fileName: item.name)
        guard format == .unknown || format == .sevenZip || format.isSupportedByBuiltInEngine else {
            throw ArchiveError.unsupportedFormat(format)
        }
        let directory = AppServiceIntegration.archiveRootDirectory()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let fileURL = directory.appendingPathComponent("archive")
            try await Self.receive(item, provider: provider, to: fileURL, progress: progress)
            await progress(ArchiveExtractProgress(step: .reading))
            // GZ·BZ2는 여는 동안 통째로 풀리므로 남은 공간도 함께 지킵니다.
            let available = AppServiceIntegration.availableTemporaryByteCount() ?? .max
            let maxExpandedBytes = min(
                ArchiveExtractLimits.expandedByteCount,
                max(0, available - ArchiveExtractLimits.freeSpaceMarginByteCount)
            )
            let content: Content
            do {
                content = try .builtIn(ArchiveFile(
                    fileURL: fileURL,
                    fileName: item.name,
                    workDirectory: directory,
                    maxExpandedBytes: Int(maxExpandedBytes)
                ))
            } catch ArchiveError.unsupportedFormat(.sevenZip) {
                content = .sevenZip(SevenZipFile(
                    fileURL: fileURL,
                    outputDirectory: directory.appendingPathComponent("extracted", isDirectory: true)
                ))
            }
            try Task.checkCancellation()
            let archive = Opened(itemID: item.id, content: content)
            opened = archive
            return archive
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// 비밀번호가 맞으면 풀 때 쓰도록 기억하고 `true`를 돌려줍니다.
    func unlock(
        _ item: VaultBrowserItem,
        password: String,
        provider: any MediaDataProvider
    ) async throws -> Bool {
        switch try await open(item, provider: provider, progress: { _ in }).content {
        case let .builtIn(archive):
            let entries = try opened?.entries ?? archive.entries(nameEncoding: .auto)
            opened?.entries = entries
            guard let confirmed = try archive.unlock(entries, password: password) else {
                return false
            }
            opened?.password = confirmed
        case let .sevenZip(archive):
            guard try archive.unlock(password: password) else {
                return false
            }
            opened?.sevenZipPassword = password
        }
        return true
    }

    func close() {
        opened = nil
        AppServiceIntegration.removeArchiveFiles()
    }

    private static func receive(
        _ item: VaultBrowserItem,
        provider: any MediaDataProvider,
        to url: URL,
        progress: @escaping ArchiveExtractActions.ProgressHandler
    ) async throws {
        await progress(ArchiveExtractProgress(step: .receiving, fraction: 0))
        let size = try await provider.plainSize(itemID: item.id)
        guard size <= ArchiveExtractLimits.archiveByteCount else {
            throw ArchiveExtractUserError(message: "압축 파일이 1GB보다 커서 이 기기에서는 풀 수 없어요.")
        }
        let available = AppServiceIntegration.availableTemporaryByteCount() ?? .max
        guard available >= size + ArchiveExtractLimits.freeSpaceMarginByteCount else {
            throw ArchiveExtractUserError(message: "기기 저장 공간이 부족해서 압축을 풀 수 없어요.")
        }
        // 파일을 메모리에 매핑해 읽으므로, 화면이 잠겨도 읽을 수 있어야 앱이 멈추지 않습니다.
        try await AppServiceIntegration.writePlainFile(
            provider: provider,
            itemID: item.id,
            plainSize: size,
            destination: url,
            protection: .completeUntilFirstUserAuthentication
        ) { fraction in
            await progress(ArchiveExtractProgress(step: .receiving, fraction: fraction))
        }
    }
}
