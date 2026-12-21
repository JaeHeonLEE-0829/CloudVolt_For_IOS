import AVFoundation
import Foundation
import VaultCore
import VaultMedia

/// 탐색기 썸네일을 만들고 `AppThumbnailCache`에 보관하는 연결부입니다.
@MainActor
extension AppServiceIntegration {
    /// 앱 실행당 활동 로그에 남기는 썸네일 실패 건수의 상한입니다.
    private static let maximumLoggedThumbnailFailures = 10

    /// 이미지·동영상 썸네일과 음악의 앨범 그림 데이터입니다. 만들 수 없으면 `nil`이라
    /// 화면이 종류 아이콘으로 폴백합니다.
    ///
    /// 한 번 만든 썸네일은 `AppThumbnailCache`(메모리 + 기기 Caches)에서
    /// 다시 꺼내 쓰므로, 같은 사진의 원본을 볼 때마다 내려받지 않습니다.
    func thumbnailData(
        for item: VaultBrowserItem,
        renditionPixelSize: Int
    ) async throws -> Data? {
        // 실목록 연동 전 목 항목은 Drive에 없으므로 건너뜁니다.
        if item.isDirectory || item.id.hasPrefix("mock-") {
            return nil
        }
        if !item.hasThumbnail {
            return nil
        }
        // 사진을 풀다가 꺼지는 것일 수 있어 안전 모드에서는 아이콘만 보여 줍니다.
        if AppRecovery.shared.isSafeMode {
            return nil
        }
        let cache = AppThumbnailCache.shared
        let key = AppThumbnailCache.key(for: item, pixelSize: renditionPixelSize)
        if let cached = await cache.cachedData(forKey: key) {
            return cached
        }
        let largePixelSize = ThumbnailRenditionSize.largePreview.pixelSize
        do {
            // 원본을 받은 김에 큰 미리보기로 만들어 두고 작은 썸네일은 거기서 줄입니다.
            // 목록에서 본 사진을 누르면 원본을 다시 받지 않고 바로 열립니다.
            let large = try await cache.thumbnail(
                forKey: AppThumbnailCache.key(for: item, pixelSize: largePixelSize),
                lane: thumbnailLane(for: item, renditionPixelSize: renditionPixelSize)
            ) { [weak self] in
                try await self?.makeLargePreview(for: item)
            }
            guard let large, renditionPixelSize < largePixelSize else {
                return large
            }
            let small = try await Self.shrink(large, maxPixelSize: renditionPixelSize)
            await cache.store(small, forKey: key)
            return small
        } catch {
            logThumbnailFailure(item, error: error)
            throw error
        }
    }

    /// 뷰어에서 연 것은 목록 썸네일 뒤에서 기다리지 않게 따로 만듭니다.
    private func thumbnailLane(for item: VaultBrowserItem, renditionPixelSize: Int) -> AppThumbnailCache.Lane {
        if renditionPixelSize >= ThumbnailRenditionSize.largePreview.pixelSize {
            return .viewer
        }
        return item.kind != .image || item.size > AppThumbnailCache.lightSourceByteLimit ? .heavy : .light
    }

    /// 1024px 미리보기를 실제로 만듭니다. 사진은 원본을 읽어 줄이고, 동영상은 대표
    /// 프레임을 뽑습니다.
    private func makeLargePreview(for item: VaultBrowserItem) async throws -> Data? {
        switch item.kind {
        case .image:
            guard item.size <= Int64(VaultMediaModule.maximumImageByteCount) else {
                return nil
            }
            let data = try await Self.readImageFile(provider: mediaProvider(), item: item)
            try Task.checkCancellation()
            return try await Self.shrink(data, maxPixelSize: ThumbnailRenditionSize.largePreview.pixelSize)
        case .video:
            if VideoThumbnailService.requiresFallback(fileName: item.name) {
                return try await makeVLCPreview(for: item)
            }
            do {
                return try await thumbnailService().makeThumbnail(
                    itemID: item.id,
                    fileName: item.name,
                    rendition: .largePreview
                )
            } catch MediaThumbnailError.frameExtractionFailed {
                // 확장자가 `.mp4`여도 AVFoundation이 영상 트랙을 그리지 못하는 파일(VP9, `hev1` HEVC 등)이
                // 있습니다. 재생할 때처럼 VLCKit으로 대표 장면을 뽑습니다.
                return try await makeVLCPreview(for: item)
            }
        case .audio:
            return try await makeAudioArtwork(for: item)
        default:
            return nil
        }
    }

    /// 음악 파일에 든 앨범 그림입니다. 재생할 때처럼 태그가 있는 부분만 읽고 파일을 다 받지 않습니다.
    private func makeAudioArtwork(for item: VaultBrowserItem) async throws -> Data? {
        let server = try await LoopbackStreamServer(provider: thumbnailService().blockCachingProvider)
        try server.start()
        defer { server.stop() }
        let url = try await Self.waitForStreamURL(server: server, itemID: item.id, fileName: item.name)
        guard let artwork = await Self.embeddedArtwork(of: AVURLAsset(url: url)) else {
            // 그림이 없는 곡입니다. 실패로 남겨야 목록을 다시 그릴 때마다 되풀이하지 않습니다.
            throw PlaybackError.engineUnavailable(
                fileExtension: MediaContentTypes.fileExtension(ofFileName: item.name)
            )
        }
        return try await Self.shrink(artwork, maxPixelSize: ThumbnailRenditionSize.largePreview.pixelSize)
    }

    /// 시스템이 못 여는 동영상은 재생할 때와 같은 주소를 VLCKit에 넘겨 장면을 뽑습니다.
    private func makeVLCPreview(for item: VaultBrowserItem) async throws -> Data? {
        let server = try await LoopbackStreamServer(provider: thumbnailService().blockCachingProvider)
        try server.start()
        defer { server.stop() }
        let url = try await Self.waitForStreamURL(server: server, itemID: item.id, fileName: item.name)
        guard let frame = await VLCThumbnailFetcher.thumbnail(url: url) else {
            // 실패로 남겨야 목록을 다시 그릴 때마다 되풀이하지 않습니다.
            throw PlaybackError.engineUnavailable(
                fileExtension: MediaContentTypes.fileExtension(ofFileName: item.name)
            )
        }
        return try await Self.shrink(frame, maxPixelSize: ThumbnailRenditionSize.largePreview.pixelSize)
    }

    /// 썸네일 실패를 종류와 오류 영역/코드만으로 기록합니다.
    ///
    /// 화면은 실패를 종류 아이콘으로 조용히 대신하므로, 기록이 없으면 썸네일이
    /// 왜 안 보이는지 알 수 없습니다. 목록 하나에서 같은 실패가 줄줄이 날 수
    /// 있어 앱 실행당 몇 건만 남깁니다. 화면에서 사라져 취소된 요청은 뺍니다.
    private func logThumbnailFailure(_ item: VaultBrowserItem, error: Error) {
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
        guard loggedThumbnailFailureCount < Self.maximumLoggedThumbnailFailures else {
            return
        }
        loggedThumbnailFailureCount += 1
        AppActivityLog.logFailure(
            category: .browser,
            action: "썸네일 만들기(종류 \(AppActivityLog.kindText(item)))",
            error: error
        )
    }
}

// MARK: - 격리가 필요 없는 도우미

extension AppServiceIntegration {
    nonisolated static func embeddedArtwork(of asset: AVURLAsset) async -> Data? {
        for entry in await (try? asset.load(.commonMetadata)) ?? [] where entry.commonKey == .commonKeyArtwork {
            if let data = try? await entry.load(.dataValue) {
                return data
            }
        }
        return nil
    }

    /// 사진 여러 장을 한꺼번에 줄일 때 화면이 멈추지 않도록 메인 스레드 밖에서 합니다.
    nonisolated static func shrink(_ data: Data, maxPixelSize: Int) async throws -> Data {
        try ThumbnailImageGenerator.makeThumbnail(data: data, maxPixelSize: maxPixelSize)
    }
}
