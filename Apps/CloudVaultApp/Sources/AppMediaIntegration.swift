import Foundation
import VaultCore
import VaultMedia
import VaultUI

/// 인앱 미디어 뷰어가 한 번에 읽는 크기 한도입니다.
enum MediaViewerLimits {
    /// 텍스트 뷰어가 읽는 최대 바이트 수입니다. 더 큰 파일은 앞부분만 보여줍니다.
    static let textByteCount: Int64 = 512 * 1_024
    /// PDF 뷰어가 메모리로 읽는 최대 바이트 수입니다.
    static let pdfByteCount: Int64 = 64 * 1_024 * 1_024
    /// 사진 뷰어가 메모리로 읽는 원본의 최대 바이트 수입니다.
    static let originalImageByteCount: Int64 = 64 * 1_024 * 1_024
    /// QuickLook 미리보기용 임시 파일의 최대 바이트 수입니다.
    static let previewFileByteCount: Int64 = 100 * 1_024 * 1_024
    /// 평문을 나눠 읽는 구간 크기입니다.
    static let readChunkByteCount: Int64 = 4 * 1_024 * 1_024
    /// 재생 서버가 준비되기를 기다리는 최대 시간(초)입니다.
    static let streamServerTimeoutSeconds: Double = 5
}

/// 실제 Drive 보관함을 인앱 미디어 뷰어(`MediaActions`)에 연결합니다.
///
/// - 사진은 기존 썸네일 경로로 큰 미리보기(1024px)를 만들고, 텍스트와
///   PDF는 평문을 구간 단위로 읽어 메모리에 올립니다.
/// - 동영상·오디오는 토큰 보호 루프백 프록시(`LoopbackStreamServer`)와
///   블록 캐시로 스트리밍합니다. 전체 파일을 먼저 내려받지 않습니다.
/// - 그 밖의 파일은 QuickLook용으로 복호화한 임시 파일을 하나만 만들고,
///   다음 파일을 열거나 로그아웃할 때 지웁니다.
/// - 사진 앱 저장은 `AppPhotoSaveIntegration.swift`가 맡습니다.
///
/// 활동 로그에는 종류·걸린 시간·오류 영역/코드만 남깁니다. 파일 이름과
/// Drive 식별자는 로그와 오류 문구에 넣지 않습니다.
@MainActor
extension AppServiceIntegration {
    /// 미디어 뷰어 액션입니다. 실제 Drive 보관함에 연결됩니다.
    func makeMediaActions() -> MediaActions {
        var actions = MediaActions(
            loadText: { [weak self] item in
                guard let self else { return "" }
                return try await viewerText(for: item)
            },
            loadPDFData: { [weak self] item in
                guard let self else { return Data() }
                return try await viewerPDFData(for: item)
            },
            streamURL: { [weak self] item in
                guard let self else { return nil }
                return try await viewerStreamURL(for: item)
            },
            thumbnailData: { [weak self] item, renditionPixelSize in
                guard let self else { return nil }
                return try await viewerImageData(
                    for: item,
                    renditionPixelSize: renditionPixelSize
                )
            },
            saveToPhotos: { [weak self] item in
                guard let self else {
                    throw MediaActionUserError(message: "사진 앱에 저장하지 못했어요. 다시 시도해 주세요.")
                }
                try await saveItemToPhotos(item)
            },
            localFileURL: { [weak self] item in
                guard let self else { return nil }
                return try await viewerLocalFileURL(for: item)
            },
            playbackDidFail: { item, errorDomain, errorCode in
                AppActivityLog.log(
                    category: .browser,
                    level: .error,
                    message: "뷰어 재생 실패 (종류 \(item.kind.koreanTitle), 영역 \(errorDomain), 코드 \(errorCode))"
                )
            }
        )
        actions.exportFile = { [weak self] item in
            guard let self else { throw CancellationError() }
            return try await exportItemForSharing(item)
        }
        actions.originalImageData = { [weak self] item in
            try await self?.viewerOriginalImage(for: item)
        }
        actions.download = { [weak self] item in
            try await self?.startDownload([item])
        }
        return actions
    }

    // MARK: - 종류별 불러오기

    /// 사진 큰 미리보기입니다. 기존 썸네일 경로를 쓰고 결과만 기록합니다.
    ///
    /// 갤러리는 옆 장도 미리 그리므로, 동영상이면 재생에 필요한 앞과 끝을 이때 받아 둡니다.
    func viewerImageData(
        for item: VaultBrowserItem,
        renditionPixelSize: Int
    ) async throws -> Data? {
        let started = Date()
        if item.kind == .video {
            prewarmStream(for: item)
        }
        do {
            let data = try await thumbnailData(
                for: item,
                renditionPixelSize: renditionPixelSize
            )
            if item.kind == .image, data != nil {
                Self.logViewerOpened(item, started: started)
            }
            return data
        } catch {
            Self.logViewerFailed(item, error: error)
            throw error
        }
    }

    /// 사진 원본입니다. 너무 크면 미리보기를 그대로 쓰도록 `nil`을 돌려줍니다.
    func viewerOriginalImage(for item: VaultBrowserItem) async throws -> Data? {
        let provider = try await mediaProvider()
        let plainSize = try await provider.plainSize(itemID: item.id)
        guard plainSize <= MediaViewerLimits.originalImageByteCount else {
            return nil
        }
        return try await Self.readPlain(provider: provider, itemID: item.id, byteCount: plainSize)
    }

    /// 텍스트 뷰어 내용입니다. 큰 파일은 앞부분만 읽습니다.
    func viewerText(for item: VaultBrowserItem) async throws -> String {
        let started = Date()
        do {
            let provider = try await mediaProvider()
            let plainSize = try await provider.plainSize(itemID: item.id)
            let limit = MediaViewerLimits.textByteCount
            let data = try await Self.readPlain(
                provider: provider,
                itemID: item.id,
                byteCount: min(plainSize, limit)
            )
            var text = Self.decodeText(data)
            if plainSize > limit {
                text += "\n\n… 파일이 커서 앞부분만 표시했어요."
            }
            Self.logViewerOpened(item, started: started)
            return text
        } catch {
            Self.logViewerFailed(item, error: error)
            throw error
        }
    }

    /// PDF 뷰어 데이터입니다. 너무 큰 파일은 안내 문구로 거절합니다.
    func viewerPDFData(for item: VaultBrowserItem) async throws -> Data {
        let started = Date()
        do {
            let provider = try await mediaProvider()
            let plainSize = try await provider.plainSize(itemID: item.id)
            guard plainSize <= MediaViewerLimits.pdfByteCount else {
                throw MediaActionUserError(message: "PDF가 너무 커서 앱 안에서 열 수 없어요.")
            }
            let data = try await Self.readPlain(
                provider: provider,
                itemID: item.id,
                byteCount: plainSize
            )
            Self.logViewerOpened(item, started: started)
            return data
        } catch {
            Self.logViewerFailed(item, error: error)
            throw error
        }
    }

    /// 실패해도 재생할 때 다시 받으므로 결과를 기다리거나 알리지 않습니다.
    private func prewarmStream(for item: VaultBrowserItem) {
        Task {
            try? await thumbnailService().blockCachingProvider.prewarm(itemID: item.id)
        }
    }

    /// 동영상·오디오 스트리밍 URL입니다.
    ///
    /// 열 때마다 프록시 서버를 새로 띄워 토큰과 포트가 바뀝니다. 이전
    /// 서버는 닫습니다. MKV 등은 같은 URL을 VLCKit이 재생합니다(`VLCVideoPlayer.swift`).
    func viewerStreamURL(for item: VaultBrowserItem) async throws -> URL? {
        let started = Date()
        do {
            let service = try await thumbnailService()
            prewarmStream(for: item)
            cachedStreamServers[item.kind]?.stop()
            let server = LoopbackStreamServer(
                provider: ReadAheadMediaDataProvider(cache: service.blockCachingProvider)
            )
            cachedStreamServers[item.kind] = server
            try server.start()
            let url = try await Self.waitForStreamURL(
                server: server,
                itemID: item.id,
                fileName: item.name
            )
            Self.logViewerOpened(item, started: started)
            return url
        } catch {
            Self.logViewerFailed(item, error: error)
            throw error
        }
    }

    /// QuickLook·공유용 로컬 파일 URL입니다.
    ///
    /// 사진·동영상·오디오·텍스트·PDF는 전용 뷰어가 따로 불러오므로 여기서
    /// 다시 내려받지 않고 `nil`을 돌려줍니다. 뷰어 화면과 QuickLook 경계가
    /// 같은 항목을 동시에 요청하므로, 진행 중인 작업이 있으면 함께 기다립니다.
    func viewerLocalFileURL(for item: VaultBrowserItem) async throws -> URL? {
        guard Self.needsPreviewFile(item) else {
            return nil
        }
        if let current = previewFileTask, current.itemID == item.id {
            return try await current.task.value
        }
        previewFileTask?.task.cancel()
        let started = Date()
        let task = Task<URL, Error> { [weak self] in
            guard let self else {
                throw CancellationError()
            }
            let provider = try await mediaProvider()
            return try await Self.writePreviewFile(
                provider: provider,
                itemID: item.id,
                fileName: item.name
            )
        }
        previewFileTask = (itemID: item.id, task: task)
        do {
            let url = try await task.value
            Self.logViewerOpened(item, started: started)
            return url
        } catch {
            // 실패한 작업을 남겨 두면 같은 항목을 다시 열 때 재시도하지 못합니다.
            if previewFileTask?.itemID == item.id {
                previewFileTask = nil
            }
            Self.logViewerFailed(item, error: error)
            throw error
        }
    }

    /// 재생 서버와 미리보기 임시 파일을 정리합니다(설정 완료·로그아웃 시).
    func invalidateMediaViewerState() {
        cachedStreamServers.values.forEach { $0.stop() }
        cachedStreamServers = [:]
        previewFileTask?.task.cancel()
        previewFileTask = nil
        Self.removePreviewFiles()
        Self.removePhotoExportFiles()
        Self.removeArchiveFiles()
    }
}

// MARK: - 격리가 필요 없는 도우미

extension AppServiceIntegration {
    /// 전용 뷰어가 없어 QuickLook 임시 파일이 필요한 항목인지 여부입니다.
    nonisolated static func needsPreviewFile(_ item: VaultBrowserItem) -> Bool {
        guard !item.isDirectory else {
            return false
        }
        switch item.kind {
        case .image, .video, .audio, .text, .folder:
            return false
        case .document:
            return !MediaViewModel.isPDF(item)
        case .archive, .app, .unknown:
            return true
        }
    }

    /// 평문 앞부분 `byteCount`바이트를 구간 단위로 읽어 모읍니다.
    nonisolated static func readPlain(
        provider: any MediaDataProvider,
        itemID: String,
        byteCount: Int64
    ) async throws -> Data {
        var data = Data()
        var offset: Int64 = 0
        while offset < byteCount {
            try Task.checkCancellation()
            let end = min(offset + MediaViewerLimits.readChunkByteCount, byteCount)
            let chunk = try await provider.readPlainRange(itemID: itemID, range: offset ..< end)
            guard !chunk.isEmpty else {
                break
            }
            data.append(chunk)
            offset += Int64(chunk.count)
        }
        return data
    }

    /// 텍스트를 UTF-16(BOM), UTF-8, 한국어 Windows(CP949) 순으로 해석합니다.
    /// 모두 실패하면 Latin-1로 읽어 내용이 비어 보이지 않게 합니다.
    nonisolated static func decodeText(_ data: Data) -> String {
        let hasUTF16ByteOrderMark = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        if hasUTF16ByteOrderMark, let text = String(data: data, encoding: .utf16) {
            return text
        }
        let koreanWindows = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.dosKorean.rawValue)
            )
        )
        // 앞부분만 읽으면 마지막 글자가 중간에서 잘릴 수 있어, 끝의 몇 바이트를
        // 떼어 가며 다시 해석합니다(UTF-8은 최대 3바이트, CP949는 1바이트).
        for (encoding, maxTrimmedByteCount) in [(String.Encoding.utf8, 3), (koreanWindows, 1)] {
            for trimmedByteCount in 0 ... maxTrimmedByteCount where data.count > trimmedByteCount {
                if let text = String(data: data.dropLast(trimmedByteCount), encoding: encoding) {
                    return text
                }
            }
        }
        // Latin-1은 모든 바이트를 글자로 바꾸므로 항상 성공합니다.
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// 리스너가 바인딩을 마치고 URL을 발급할 때까지 짧게 기다립니다.
    nonisolated static func waitForStreamURL(
        server: LoopbackStreamServer,
        itemID: String,
        fileName: String
    ) async throws -> URL {
        let deadline = Date().addingTimeInterval(MediaViewerLimits.streamServerTimeoutSeconds)
        while Date() < deadline {
            try Task.checkCancellation()
            if let url = server.url(itemID: itemID, fileName: fileName) {
                return url
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw LoopbackStreamServerError.bindFailed
    }

    /// 미리보기 임시 파일을 두는 폴더입니다. 한 번에 파일 하나만 둡니다.
    nonisolated static func previewRootDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudVaultPreview", isDirectory: true)
    }

    /// 복호화된 미리보기 임시 파일을 모두 지웁니다.
    nonisolated static func removePreviewFiles() {
        try? FileManager.default.removeItem(at: previewRootDirectory())
    }

    /// 평문을 구간 단위로 읽어 임시 파일로 씁니다. 이전 미리보기는 먼저 지웁니다.
    nonisolated static func writePreviewFile(
        provider: any MediaDataProvider,
        itemID: String,
        fileName: String
    ) async throws -> URL {
        let plainSize = try await provider.plainSize(itemID: itemID)
        guard plainSize <= MediaViewerLimits.previewFileByteCount else {
            throw MediaActionUserError(message: "파일이 너무 커서 앱 안에서 미리 볼 수 없어요.")
        }
        removePreviewFiles()
        let directory = previewRootDirectory()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let baseName = (fileName as NSString).lastPathComponent
        let destination = directory.appendingPathComponent(baseName.isEmpty ? "file" : baseName)
        let created = FileManager.default.createFile(
            atPath: destination.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        guard created else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while offset < plainSize {
            try Task.checkCancellation()
            let end = min(offset + MediaViewerLimits.readChunkByteCount, plainSize)
            let chunk = try await provider.readPlainRange(itemID: itemID, range: offset ..< end)
            guard !chunk.isEmpty else {
                break
            }
            try handle.write(contentsOf: chunk)
            offset += Int64(chunk.count)
        }
        return destination
    }

    /// 뷰어가 항목을 연 결과를 종류와 걸린 시간만으로 기록합니다.
    nonisolated static func logViewerOpened(_ item: VaultBrowserItem, started: Date) {
        let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
        AppActivityLog.log(
            category: .browser,
            message: "뷰어 열기 성공 (종류 \(item.kind.koreanTitle), \(seconds)초)"
        )
    }

    /// 뷰어 열기 실패를 종류와 오류 영역/코드만으로 기록합니다.
    /// 항목을 넘기다 취소된 경우는 실패로 남기지 않습니다.
    nonisolated static func logViewerFailed(_ item: VaultBrowserItem, error: Error) {
        // MKV 등은 VLCKit이 재생하므로 대표 장면이 없는 것이 정상입니다.
        if case PlaybackError.engineUnavailable = error {
            return
        }
        if error is CancellationError {
            return
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return
        }
        if let userError = error as? MediaActionUserError {
            AppActivityLog.log(
                category: .browser,
                level: .warning,
                message: "뷰어 열기 거절 (종류 \(item.kind.koreanTitle)): \(userError.message)"
            )
            return
        }
        AppActivityLog.logFailure(
            category: .browser,
            action: "뷰어 열기(종류 \(item.kind.koreanTitle))",
            error: error
        )
    }
}
