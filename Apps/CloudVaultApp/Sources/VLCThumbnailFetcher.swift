import Foundation
import MobileVLCKit
import UIKit

/// VLCKit이 여는 동영상(MKV, WEBM, DIVX 등)의 대표 장면을 뽑습니다.
///
/// VLC 플레이어를 하나 더 띄우는 일이라 한 번에 하나씩만 합니다.
@MainActor
final class VLCThumbnailFetcher: NSObject, VLCMediaThumbnailerDelegate {
    /// VLCKit의 자체 제한 시간은 다른 스레드에서 걸리면 울리지 않아 따로 둡니다.
    private static let timeout: Duration = .seconds(40)
    private static var queueTail: Task<Data?, Never>?
    /// shortcut: 제한 시간을 넘긴 추출기는 멈출 방법이 없어 붙잡아 둡니다(해제되면 VLCKit이 죽을 수 있음).
    /// 이런 파일이 많아 메모리가 문제 되면 VLCKit 4의 썸네일 API로 옮기세요.
    private static var abandoned: [VLCThumbnailFetcher] = []

    private var thumbnailer: VLCMediaThumbnailer?
    private var continuation: CheckedContinuation<Data?, Never>?

    /// JPEG 데이터입니다. 장면을 얻지 못하면 `nil`입니다.
    static func thumbnail(url: URL) async -> Data? {
        let previous = queueTail
        let task = Task { @MainActor in
            _ = await previous?.value
            return await VLCThumbnailFetcher().fetch(url: url)
        }
        queueTail = task
        return await task.value
    }

    private func fetch(url: URL) async -> Data? {
        // 기본 로그에는 파일 이름과 토큰이 든 주소가 남을 수 있어 모두 버립니다.
        VLCLibrary.shared().loggers = nil
        let timer = Task { [weak self] in
            try? await Task.sleep(for: Self.timeout)
            if !Task.isCancelled, let self {
                Self.abandoned.append(self)
                finish(nil)
            }
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let thumbnailer = VLCMediaThumbnailer(media: VLCMedia(url: url), andDelegate: self)
            // 화면 비율은 VLCKit이 맞추고, 이 크기는 짧은 변의 기준이 됩니다.
            thumbnailer.thumbnailWidth = 640
            thumbnailer.thumbnailHeight = 640
            self.thumbnailer = thumbnailer
            thumbnailer.fetchThumbnail()
        }
    }

    private func finish(_ data: Data?) {
        continuation?.resume(returning: data)
        continuation = nil
    }

    nonisolated func mediaThumbnailerDidTimeOut(_: VLCMediaThumbnailer) {
        Task { @MainActor in finish(nil) }
    }

    nonisolated func mediaThumbnailer(_: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        let data = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.85)
        Task { @MainActor in finish(data) }
    }
}
