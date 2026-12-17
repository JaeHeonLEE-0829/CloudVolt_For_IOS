import Foundation
import VaultCore
import VaultMedia

/// 탐색기 썸네일을 만들고 `AppThumbnailCache`에 보관하는 연결부입니다.
@MainActor
extension AppServiceIntegration {
    /// 앱 실행당 활동 로그에 남기는 썸네일 실패 건수의 상한입니다.
    private static let maximumLoggedThumbnailFailures = 10

    /// 이미지·동영상 썸네일 데이터입니다. 만들 수 없으면 `nil`이라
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
        if item.kind != .image, item.kind != .video {
            return nil
        }
        let key = AppThumbnailCache.key(
            itemID: item.id,
            size: item.size,
            modifiedAt: item.modifiedAt,
            pixelSize: renditionPixelSize
        )
        do {
            let isHeavy = item.kind == .video || item.size > AppThumbnailCache.lightSourceByteLimit
            return try await AppThumbnailCache.shared.thumbnail(forKey: key, isHeavy: isHeavy) { [weak self] in
                guard let self else {
                    return nil
                }
                return try await makeThumbnailData(
                    for: item,
                    renditionPixelSize: renditionPixelSize
                )
            }
        } catch {
            logThumbnailFailure(item, error: error)
            throw error
        }
    }

    /// 썸네일을 실제로 만듭니다. 사진은 원본을 읽어 줄이고, 동영상은 대표
    /// 프레임을 뽑습니다.
    private func makeThumbnailData(
        for item: VaultBrowserItem,
        renditionPixelSize: Int
    ) async throws -> Data? {
        switch item.kind {
        case .image:
            let provider = try await mediaProvider()
            let plainSize = item.size > 0
                ? item.size
                : try await provider.plainSize(itemID: item.id)
            guard plainSize > 0,
                  plainSize <= Int64(VaultMediaModule.maximumImageByteCount)
            else {
                return nil
            }
            return try await Self.makeImageThumbnail(
                provider: provider,
                itemID: item.id,
                maxPixelSize: renditionPixelSize
            )
        case .video:
            let service = try await thumbnailService()
            return try await service.makeThumbnail(
                itemID: item.id,
                fileName: item.name,
                rendition: Self.thumbnailRendition(pixelSize: renditionPixelSize)
            )
        default:
            return nil
        }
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
            action: "썸네일 만들기(종류 \(item.kind.koreanTitle))",
            error: error
        )
    }

    private static func thumbnailRendition(pixelSize: Int) -> ThumbnailRendition {
        switch pixelSize {
        case ...ThumbnailRendition.small.maxPixelSize:
            .small
        case ...ThumbnailRendition.medium.maxPixelSize:
            .medium
        case ...ThumbnailRendition.primary.maxPixelSize:
            .primary
        default:
            .largePreview
        }
    }
}

// MARK: - 격리가 필요 없는 도우미

extension AppServiceIntegration {
    /// 원본을 읽고 줄이는 일을 메인 스레드 밖에서 합니다. 목록에서 사진 여러
    /// 장의 썸네일을 한꺼번에 만들 때 화면이 멈추지 않게 하기 위해서입니다.
    /// 행이 화면에서 사라지면 받던 것도 바로 멈춥니다.
    nonisolated static func makeImageThumbnail(
        provider: DriveMediaDataProvider,
        itemID: String,
        maxPixelSize: Int
    ) async throws -> Data {
        let data = try await provider.readWholeFile(itemID: itemID)
        try Task.checkCancellation()
        return try ThumbnailImageGenerator.makeThumbnail(data: data, maxPixelSize: maxPixelSize)
    }
}
