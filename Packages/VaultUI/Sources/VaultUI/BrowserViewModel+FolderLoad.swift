import Foundation
import VaultCore

/// 폴더 하나를 바로 불러온 상태입니다.
public enum BrowserFolderLoadState: Equatable, Sendable {
    case loading
    case loaded
    case failed
}

/// 현재 폴더에 보여 줄 항목이 없을 때의 화면 상태입니다.
public enum BrowserEmptyFolderState: Equatable, Sendable {
    /// 아직 불러오는 중입니다.
    case loading
    /// 이 폴더를 불러오지 못했습니다. 다시 시도할 수 있습니다.
    case failed
    /// 불러왔고 항목이 없습니다.
    case empty
}

/// 연 폴더만 바로 불러오는 경로입니다.
///
/// 전체 목록(`refreshItems`)은 보관함을 위 단계부터 차례로 순회하므로,
/// 큰 보관함에서는 깊은 폴더의 내용이 도착하기까지 몇 분이 걸릴 수
/// 있습니다. 그동안 사용자가 연 폴더는 직속 항목만 한 번 조회해 먼저
/// 보여 주고, 전체 목록이 끝나면 그 목록이 기준이 됩니다.
@MainActor
public extension BrowserViewModel {
    /// 현재 폴더에 보여 줄 항목이 없을 때 무엇을 보여 줄지입니다.
    var emptyFolderState: BrowserEmptyFolderState {
        switch folderLoadStates[currentPath] {
        case .loading:
            .loading
        case .failed:
            .failed
        case .loaded:
            .empty
        case nil:
            isLoadingItems && !hasCompleteLiveListing ? BrowserEmptyFolderState.loading : .empty
        }
    }

    /// 불러오는 중 화면의 안내 문구입니다.
    var loadingFolderMessage: String {
        currentPath == VaultPath.root ? "보관함을 불러오는 중이에요…" : "폴더를 불러오는 중이에요…"
    }

    /// 현재 폴더의 직속 항목을 아직 모르면 그 폴더만 바로 불러옵니다.
    ///
    /// 화면 수명과 무관한 작업으로 돌려, 불러오는 중에 다른 폴더로
    /// 옮겨도 결과를 버리지 않습니다. 루트는 전체 목록의 첫 단계가
    /// 바로 가져오므로 여기서는 다루지 않습니다.
    func loadCurrentFolderIfNeeded() {
        let path = currentPath
        guard actions.loadFolderItems != nil,
              !hasCompleteLiveListing,
              path != VaultPath.root,
              folderLoadStates[path] != .loading,
              folderLoadStates[path] != .loaded,
              folderItem(atPath: path) != nil,
              !allItems.contains(where: { VaultPath.parent(of: $0.path) == path })
        else {
            return
        }
        Task { [weak self] in
            await self?.loadFolderDirectly(path: path)
        }
    }

    /// 현재 폴더를 바로 다시 불러옵니다(당겨서 새로 고침·다시 시도).
    ///
    /// 현재 폴더는 요청 한 번으로 먼저 갱신하고, 전체 목록은 돌고
    /// 있지 않을 때만 뒤에서 이어 갱신합니다. 바로 불러오기 경로가
    /// 없으면(미리보기·테스트) 전체 목록을 다시 불러옵니다.
    func refreshCurrentFolder() async {
        guard actions.loadFolderItems != nil else {
            await refreshItems()
            return
        }
        await loadFolderDirectly(path: currentPath)
        guard !isLoadingItems else {
            return
        }
        Task { [weak self] in
            await self?.refreshItems()
        }
    }

    /// 폴더 하나의 직속 항목을 바로 불러와 목록에 합칩니다.
    ///
    /// 폴더 항목을 아직 모르면(루트 제외) 아무것도 하지 않습니다.
    /// 전체 목록이 그 폴더에 닿으면 `applyPartialItems`가 다시 시도합니다.
    func loadFolderDirectly(path: String) async {
        guard let loadFolderItems = actions.loadFolderItems,
              folderLoadStates[path] != .loading
        else {
            return
        }
        let folderID = folderItem(atPath: path)?.id
        guard folderID != nil || path == VaultPath.root else {
            return
        }
        folderLoadStates[path] = .loading
        do {
            let children = try await loadFolderItems(folderID, path)
            directFolderItems[path] = children
            replaceDirectChildren(of: path, with: children)
            folderLoadStates[path] = .loaded
            hasLoadedLiveItems = actions.isLiveDataSource
        } catch {
            if Task.isCancelled {
                folderLoadStates[path] = nil
            } else {
                folderLoadStates[path] = .failed
                presentError(error)
            }
        }
    }

    /// 부분 목록에, 바로 불러온 폴더 항목 중 아직 없는 것을 더합니다.
    func mergingDirectFolderItems(
        into items: [VaultBrowserItem]
    ) -> [VaultBrowserItem] {
        guard !directFolderItems.isEmpty else {
            return items
        }
        var knownIDs = Set(items.map(\.id))
        var merged = items
        for children in directFolderItems.values {
            for child in children where knownIDs.insert(child.id).inserted {
                merged.append(child)
            }
        }
        return merged
    }

    private func folderItem(atPath path: String) -> VaultBrowserItem? {
        allItems.first { $0.isDirectory && $0.path == path }
    }

    /// 폴더의 직속 항목을 방금 불러온 목록으로 바꿉니다.
    private func replaceDirectChildren(
        of path: String,
        with children: [VaultBrowserItem]
    ) {
        let childIDs = Set(children.map(\.id))
        var items = allItems.filter {
            VaultPath.parent(of: $0.path) != path && !childIDs.contains($0.id)
        }
        items.append(contentsOf: children)
        allItems = items
    }
}
