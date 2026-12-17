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
/// 큰 보관함은 전체를 읽는 데 한 시간 가까이 걸리므로, 사용자가 연 폴더의
/// 직속 항목만 한 번 조회해 보여 줍니다(이슈 #12).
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
            actions.loadFolderItems != nil || isLoadingItems ? BrowserEmptyFolderState.loading : .empty
        }
    }

    /// 불러오는 중 화면의 안내 문구입니다.
    var loadingFolderMessage: String {
        currentPath == VaultPath.root ? "보관함을 불러오는 중이에요…" : "폴더를 불러오는 중이에요…"
    }

    /// 현재 폴더의 직속 항목을 아직 모르면 그 폴더만 바로 불러옵니다.
    ///
    /// 화면 수명과 무관한 작업으로 돌려, 불러오는 중에 다른 폴더로
    /// 옮겨도 결과를 버리지 않습니다. 루트는 `refreshItems()`가 가져옵니다.
    func loadCurrentFolderIfNeeded() {
        let path = currentPath
        guard actions.loadFolderItems != nil,
              path != VaultPath.root,
              folderLoadStates[path] != .loading,
              folderLoadStates[path] != .loaded
        else {
            return
        }
        Task { [weak self] in
            await self?.loadFolderDirectly(path: path)
        }
    }

    /// 현재 폴더를 바로 다시 불러옵니다(당겨서 새로 고침·다시 시도).
    ///
    /// 바로 불러오기 경로가 없으면(미리보기·테스트) 전체 목록을 다시 불러옵니다.
    func refreshCurrentFolder() async {
        guard actions.loadFolderItems != nil else {
            await refreshItems()
            return
        }
        await loadFolderDirectly(path: currentPath)
    }

    /// 폴더 하나의 직속 항목을 바로 불러와 목록에 합칩니다.
    ///
    /// 검색이나 즐겨찾기로 바로 와서 폴더 항목을 아직 모르면 어댑터가 경로로 찾습니다.
    func loadFolderDirectly(path: String) async {
        guard let loadFolderItems = actions.loadFolderItems,
              folderLoadStates[path] != .loading
        else {
            return
        }
        let folderID = folderItem(atPath: path)?.id
        folderLoadStates[path] = .loading
        do {
            let children = try await loadFolderItems(folderID, path)
            replaceDirectChildren(of: path, with: children)
            folderLoadStates[path] = .loaded
            automaticReloadCounts[path] = nil
            hasLoadedLiveItems = actions.isLiveDataSource
        } catch {
            if Task.isCancelled {
                folderLoadStates[path] = nil
            } else {
                folderLoadStates[path] = .failed
                // 빈 화면에 이유가 보이고 저절로 다시 하므로 창을 또 띄우지 않습니다.
                if isTemporaryFailure(error), children(of: path).isEmpty {
                    scheduleAutomaticReload(of: path)
                } else {
                    presentError(error)
                }
            }
        }
    }

    /// 인터넷이 다시 연결되면 실패한 화면을 이어서 불러옵니다.
    func reloadAfterReconnect() async {
        automaticReloadCounts = [:]
        if folderLoadStates[currentPath] == .failed {
            await loadFolderDirectly(path: currentPath)
        }
    }

    /// 사용자가 그 폴더를 계속 보고 있을 때만 몇 번 다시 불러옵니다.
    private func scheduleAutomaticReload(of path: String) {
        let count = automaticReloadCounts[path, default: 0]
        guard count < automaticReloadDelays.count else {
            return
        }
        automaticReloadCounts[path] = count + 1
        let delay = automaticReloadDelays[count]
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, currentPath == path, folderLoadStates[path] == .failed else {
                return
            }
            await loadFolderDirectly(path: path)
        }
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
        // 없어진 폴더는 전에 열어 둔 안의 항목까지 함께 지웁니다.
        let removedFolders = self.children(of: path)
            .filter { $0.isDirectory && !childIDs.contains($0.id) }
            .map { $0.path + "/" }
        var items = allItems.filter { item in
            VaultPath.parent(of: item.path) != path
                && !childIDs.contains(item.id)
                && !removedFolders.contains { item.path.hasPrefix($0) }
        }
        items.append(contentsOf: children)
        allItems = items
    }
}
