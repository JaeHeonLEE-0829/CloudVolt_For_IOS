import Foundation
import Network
import VaultCore

/// 스크롤해서 곧 보일 사진의 썸네일을 미리 만듭니다.
extension BrowserViewModel {
    /// 미리 만드는 사진 수입니다. 아이콘 보기로 한두 화면쯤입니다.
    private static let prefetchCount = 12

    private static let networkMonitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: .global(qos: .utility))
        return monitor
    }()

    /// `item`이 화면에 나타났을 때 그 뒤의 사진을 준비합니다. 멀어진 것은 멈춥니다.
    ///
    /// 동영상은 하나에 몇 MB씩 받으므로 보일 때만 만들고, 셀룰러에서는 데이터를 아끼려고 하지 않습니다.
    func prefetchThumbnails(after item: VaultBrowserItem, in items: [VaultBrowserItem]) {
        let path = Self.networkMonitor.currentPath
        guard !path.isExpensive, !path.isConstrained,
              let index = items.firstIndex(where: { $0.id == item.id })
        else {
            return
        }
        let end = min(index + Self.prefetchCount + 1, items.count)
        let nearby = Set(items[max(0, index - Self.prefetchCount) ..< end].map(\.id))
        for (id, task) in thumbnailPrefetches where !nearby.contains(id) {
            task.cancel()
            thumbnailPrefetches[id] = nil
        }
        for next in items[(index + 1) ..< end] where next.kind == .image && thumbnailPrefetches[next.id] == nil {
            thumbnailPrefetches[next.id] = Task {
                // 빠르게 넘기는 동안 지나가는 사진은 받지 않습니다.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                _ = await thumbnailData(for: next)
            }
        }
    }

    func cancelThumbnailPrefetches() {
        thumbnailPrefetches.values.forEach { $0.cancel() }
        thumbnailPrefetches = [:]
    }
}
