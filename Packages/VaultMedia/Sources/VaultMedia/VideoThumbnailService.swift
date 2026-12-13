import Foundation

#if canImport(AVFoundation) && canImport(ImageIO) && canImport(Network)
    import AVFoundation
#endif

/// 동영상 썸네일 실추출 서비스입니다.
///
/// 흐름은 기획(PRD 5.5) 그대로입니다.
/// 1. `BlockCachingMediaDataProvider`로 HEAD 2블록 + TAIL 1블록을 먼저
///    확보합니다(1MB 블록, 최대 64MB 캐시).
/// 2. 토큰 보호 루프백 프록시(`LoopbackStreamServer`)가 발급한 URL로
///    `AVURLAsset`을 만듭니다. AVFoundation의 Range 요청은 프록시를 거쳐
///    블록 캐시에서 공급되므로 전체 파일을 내려받지 않습니다.
/// 3. `AVAssetImageGenerator`로 전체 길이 10% 지점 키프레임을 뽑습니다.
///
/// MKV/AVI/WMV/FLV 등 AVFoundation이 열지 못하는 형식은 VLCKit 폴백
/// 대상입니다. VLCKit 도입(라이선스·배포 방식) 결정 전까지는 여기서
/// `PlaybackError.engineUnavailable`을 던져 경계만 유지합니다.
/// 실제 추출은 Apple 플랫폼에서만 컴파일되며, 폴백 판정과 블록 준비는
/// Linux에서도 테스트할 수 있습니다.
public struct VideoThumbnailService: Sendable {
    /// 블록 캐시를 감싼 공급자입니다. 캐시 비우기 등 관리에 재사용하세요.
    public let blockCachingProvider: BlockCachingMediaDataProvider

    /// 평문 공급자를 블록 캐시로 감싸 서비스를 만듭니다.
    public init(provider: any MediaDataProvider) {
        blockCachingProvider = BlockCachingMediaDataProvider(base: provider)
    }

    /// 이미 만든 블록 캐시 공급자를 공유합니다(재생 경로와 캐시 공유 시).
    public init(blockCachingProvider: BlockCachingMediaDataProvider) {
        self.blockCachingProvider = blockCachingProvider
    }

    /// 이 파일이 VLCKit 폴백 대상 형식인지 판정합니다.
    public static func requiresFallback(fileName: String) -> Bool {
        let ext = MediaContentTypes.fileExtension(ofFileName: fileName)
        return MediaPlaybackRouter.preferredEngineKind(fileExtension: ext) == .vlcFallback
    }

    /// 썸네일 추출 전에 HEAD/TAIL 블록을 확보합니다.
    /// 폴백 대상 형식이거나 항목을 읽을 수 없으면 오류를 던집니다.
    @discardableResult
    public func prepare(itemID: String, fileName: String) async throws -> Int64 {
        guard !Self.requiresFallback(fileName: fileName) else {
            throw PlaybackError.engineUnavailable(
                fileExtension: MediaContentTypes.fileExtension(ofFileName: fileName)
            )
        }
        return try await blockCachingProvider.prepareForThumbnail(itemID: itemID)
    }

    #if canImport(AVFoundation) && canImport(ImageIO) && canImport(Network)
        /// 루프백 프록시 + 블록 캐시 경계로 10% 지점 썸네일(JPEG)을 만듭니다.
        ///
        /// 프록시 서버는 호출마다 새로 띄우고 끝나면 내립니다. 토큰이
        /// 매번 바뀌어 URL이 재사용되지 않으며, 동시 호출도 서로 간섭하지
        /// 않습니다. 블록 캐시는 서비스 인스턴스 안에서 공유됩니다.
        public func makeThumbnail(
            itemID: String,
            fileName: String,
            rendition: ThumbnailRendition = .primary,
            atFraction fraction: Double = VideoThumbnailPosition.defaultFraction
        ) async throws -> Data {
            _ = try await prepare(itemID: itemID, fileName: fileName)

            let server = LoopbackStreamServer(provider: blockCachingProvider)
            try server.start()
            defer { server.stop() }

            let url = try await Self.waitForStreamURL(
                server: server, itemID: itemID, fileName: fileName
            )
            let asset = AVURLAsset(url: url)
            return try await VideoThumbnailGenerator.makeThumbnail(
                asset: asset,
                rendition: rendition,
                atFraction: fraction
            )
        }

        /// 리스너가 바인딩을 마치고 URL을 발급할 때까지 짧게 기다립니다.
        private static func waitForStreamURL(
            server: LoopbackStreamServer,
            itemID: String,
            fileName: String,
            timeoutSeconds: Double = 5
        ) async throws -> URL {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                try Task.checkCancellation()
                if let url = server.url(itemID: itemID, fileName: fileName) {
                    return url
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw MediaThumbnailError.streamServerUnavailable
        }
    #endif
}
