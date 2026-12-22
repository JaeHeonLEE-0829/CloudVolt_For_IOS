import SwiftUI
import UIKit
import VaultCore

/// 보관함 탐색기 루트입니다. iPhone은 4탭, iPad는 사이드바와 내용 화면으로 적응합니다.
public struct VaultBrowserRootView: View {
    @State private var viewModel: BrowserViewModel
    @State private var searchViewModel: SearchViewModel
    @State private var trashViewModel: TrashViewModel
    @State private var transferViewModel: TransferViewModel
    @State private var mediaViewModel: MediaViewModel
    @State private var safetyViewModel: SafetyViewModel
    @State private var selectedTab: BrowserTab = .vault
    @State private var showsMusic = false
    /// 작은 화면을 눌러 다시 연 뷰어입니다.
    @State private var showsExpandedViewer = false
    /// 아이패드 사이드바에서 펼쳐 둔 폴더 경로입니다.
    @State private var expandedFolders: Set<String> = []
    @State private var scrollToTopToken = 0
    /// 아이패드 내용 화면의 이동 경로입니다. 더보기 안의 화면이 여기에 쌓이고, 탭을 바꿀 때 비워 걷어 냅니다.
    @State private var detailPath = NavigationPath()
    /// 같은 탭을 다시 누르면 올려, 그 탭의 첫 화면으로 돌아가게 합니다.
    @State private var detailResetToken = 0

    /// 재생 캐시 설정 화면에 넘길 실제 저장소 경계입니다.
    private let playbackCacheActions: PlaybackCacheSettingsActions?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(
        viewModel: BrowserViewModel = BrowserViewModel(),
        searchViewModel: SearchViewModel = SearchViewModel(),
        trashViewModel: TrashViewModel = TrashViewModel(),
        transferViewModel: TransferViewModel = TransferViewModel(),
        mediaViewModel: MediaViewModel = MediaViewModel(),
        safetyViewModel: SafetyViewModel = SafetyViewModel(),
        playbackCacheActions: PlaybackCacheSettingsActions? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        _searchViewModel = State(initialValue: searchViewModel)
        _trashViewModel = State(initialValue: trashViewModel)
        _transferViewModel = State(initialValue: transferViewModel)
        _mediaViewModel = State(initialValue: mediaViewModel)
        _safetyViewModel = State(initialValue: safetyViewModel)
        self.playbackCacheActions = playbackCacheActions
    }

    /// iPhone은 가로로 돌려도 탭 화면을 유지합니다. 큰 iPhone은 가로에서 폭 분류가 바뀌는데,
    /// 그때 화면을 갈아 끼우면 열어 둔 뷰어와 시트가 닫힙니다.
    private var usesTabs: Bool {
        horizontalSizeClass == .compact || UIDevice.current.userInterfaceIdiom == .phone
    }

    /// 검색 결과 점프: 보관함 탭으로 돌아가 원본 폴더를 열고 항목을 선택합니다.
    private func handleJump(_ target: SearchJumpTarget) {
        selectedTab = .vault
        viewModel.jump(to: target)
    }

    public var body: some View {
        Group {
            if usesTabs {
                compactTabs
                    .environment(\.horizontalSizeClass, .compact)
            } else {
                regularSplitView
            }
        }
        .tint(CloudVaultDesignTokens.primaryAccent)
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if !NetworkStatus.shared.isOnline {
                    Label("인터넷에 연결되어 있지 않아요", systemImage: "wifi.slash")
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                }
                // 전송 탭 밖에서도 진행 상황을 볼 수 있는 미니 바입니다.
                if selectedTab != .transfers, transferViewModel.miniBarState.isVisible {
                    MiniTransferBar(state: transferViewModel.miniBarState) {
                        selectedTab = .transfers
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if mediaViewModel.music.currentItem != nil {
                    MiniMusicBar(player: mediaViewModel.music) { showsMusic = true }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, usesTabs ? 64 : 16)
        }
        .overlay {
            MiniVideoPlayer(viewModel: mediaViewModel, bottomInset: usesTabs ? 124 : 24)
        }
        .animation(.easeInOut(duration: 0.2), value: mediaViewModel.isMiniPlayer)
        .onChange(of: mediaViewModel.music.isPlaying) { _, isPlaying in
            // 작은 화면으로 동영상을 보다가 음악을 틀면 두 소리가 겹치지 않게 동영상을 멈춥니다.
            if isPlaying, mediaViewModel.isPlaying {
                mediaViewModel.togglePlay()
            }
        }
        .onChange(of: mediaViewModel.expandRequestCount) { _, _ in
            showsExpandedViewer = true
        }
        .fullScreenCover(isPresented: $showsExpandedViewer, onDismiss: { mediaViewModel.viewerDidDismiss() }, content: {
            NavigationStack {
                MediaViewerView(viewModel: mediaViewModel) {
                    showsExpandedViewer = false
                }
            }
        })
        .sheet(isPresented: $showsMusic) {
            NowPlayingView(player: mediaViewModel.music)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .animation(.easeInOut(duration: 0.2), value: transferViewModel.miniBarState.isVisible)
        .animation(.easeInOut(duration: 0.2), value: mediaViewModel.music.currentItem == nil)
        .onChange(of: selectedTab) { _, tab in
            // 더보기 안의 화면(설정 등)에서 다른 탭으로 가면 그 화면을 걷어 냅니다.
            detailPath = NavigationPath()
            if tab != .vault {
                // 즐겨찾기에서 연 폴더 탐색은 보관함 탭을 떠나면 끝냅니다.
                viewModel.endFavoritesEntry()
            }
            if tab == .search {
                searchViewModel.currentFolderPath = viewModel.currentPath
            }
        }
        .onChange(of: NetworkStatus.shared.isOnline) { _, isOnline in
            if isOnline {
                Task { await viewModel.reloadAfterReconnect() }
            }
        }
        .onChange(of: transferViewModel.finishedUploadCount) { old, new in
            if new > old {
                Task { await viewModel.refreshCurrentFolder() }
            }
        }
        .task {
            transferViewModel.startPolling()
            await viewModel.refreshHiddenItems()
        }
    }

    private var vaultView: some View {
        BrowserContentView(
            viewModel: viewModel,
            mediaViewModel: mediaViewModel,
            activeTransferCount: transferViewModel.hasActiveTransfers ? transferViewModel.remainingItemCount : 0,
            onSearch: { selectedTab = .search },
            onShowTransfers: { selectedTab = .transfers },
            onOpenMusic: { showsMusic = true },
            scrollToTopToken: scrollToTopToken,
            onReturnToFavorites: { selectedTab = .favorites }
        )
    }

    private var favoritesView: some View {
        FavoritesView(
            viewModel: viewModel,
            mediaViewModel: mediaViewModel,
            onOpenFolder: { path in
                selectedTab = .vault
                viewModel.openFromFavorites(path: path)
            },
            onJump: { target in
                selectedTab = .vault
                viewModel.jumpFromFavorites(to: target)
            },
            onOpenMusic: { showsMusic = true }
        )
    }

    /// 아이패드에서는 경로를 묶은 스택을 씁니다. 경로 없는 스택은 "더보기 > 설정"처럼 안으로 들어간
    /// 화면이 남아, 사이드바에서 다른 탭이나 폴더를 눌러도 내용이 바뀌지 않았습니다.
    @ViewBuilder
    private func stack(@ViewBuilder _ root: () -> some View) -> some View {
        if usesTabs {
            NavigationStack(root: root)
        } else {
            NavigationStack(path: $detailPath, root: root)
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: BrowserTab) -> some View {
        switch tab {
        case .vault:
            stack { vaultView }
        case .favorites:
            favoritesView
        case .transfers:
            stack {
                TransferListView(viewModel: transferViewModel) { path in
                    selectedTab = .vault
                    viewModel.navigate(to: path)
                    // 전에 열어 둔 폴더면 방금 올린 파일이 빠진 목록이 남아 있습니다.
                    Task { await viewModel.refreshCurrentFolder() }
                }
            }
        case .search:
            stack { VaultSearchView(viewModel: searchViewModel, browserViewModel: viewModel, onJump: handleJump) }
        case .more:
            stack {
                VaultMoreView(
                    trashViewModel: trashViewModel,
                    safetyViewModel: safetyViewModel,
                    browserViewModel: viewModel,
                    playbackCacheActions: playbackCacheActions,
                    mediaViewModel: mediaViewModel,
                    onOpenMusic: { showsMusic = true }
                )
            }
        }
    }

    private var compactTabs: some View {
        TabView(selection: $selectedTab) {
            ForEach(BrowserTab.allCases, id: \.self) { tab in
                tabContent(tab)
                    .tabItem {
                        Label(tab.koreanTitle, systemImage: tab.systemImage)
                    }
                    .tag(tab)
            }
        }
    }
}

/// 아이패드 사이드바 화면입니다.
extension VaultBrowserRootView {
    private func selectSidebarTab(_ tab: BrowserTab) {
        if tab == .vault, selectedTab == .vault {
            scrollToTopToken += 1
        } else if tab == selectedTab {
            detailResetToken += 1
        }
        detailPath = NavigationPath()
        selectedTab = tab
    }

    /// 다른 폴더는 열면서 펼치고, 이미 열려 있는 폴더는 접거나 펼칩니다.
    private func openSidebarFolder(_ path: String) {
        guard selectedTab != .vault || viewModel.currentPath != path else {
            toggleSidebarFolder(path)
            return
        }
        detailPath = NavigationPath()
        selectedTab = .vault
        viewModel.navigate(to: path)
        expandSidebarFolder(path)
    }

    private func toggleSidebarFolder(_ path: String) {
        if expandedFolders.contains(path) {
            expandedFolders.remove(path)
        } else {
            expandSidebarFolder(path)
        }
    }

    private func expandSidebarFolder(_ path: String) {
        expandedFolders.insert(path)
        if viewModel.folderLoadStates[path] != .loaded {
            Task { await viewModel.loadFolderDirectly(path: path) }
        }
    }

    private var regularSplitView: some View {
        NavigationSplitView {
            List {
                Section {
                    // 선택 목록은 이미 고른 줄을 다시 눌러도 알려 주지 않아 단추로 둡니다.
                    ForEach(BrowserTab.allCases, id: \.self) { tab in
                        Button {
                            selectSidebarTab(tab)
                        } label: {
                            Label(tab.koreanTitle, systemImage: tab.systemImage)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .tint(.primary)
                        .listRowBackground(selectedTab == tab ? SidebarHighlight() : nil)
                        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                        .accessibilityHint(tab == .vault ? "보관함에서 다시 누르면 맨 위로 올라가요" : "")
                    }
                }
                Section("폴더") {
                    ForEach(viewModel.sidebarFolderRows(expanded: expandedFolders)) { row in
                        let path = row.folder.path
                        SidebarFolderRowView(
                            row: row,
                            isCurrent: selectedTab == .vault && viewModel.currentPath == path,
                            isExpanded: expandedFolders.contains(path),
                            canExpand: viewModel.sidebarCanExpand(row.folder),
                            isLoading: viewModel.folderLoadStates[path] == .loading,
                            onOpen: { openSidebarFolder(path) },
                            onToggle: { toggleSidebarFolder(path) }
                        )
                    }
                }
            }
            .navigationTitle("CloudVault")
            // 내용 화면에서 폴더를 옮겨도 그 폴더가 사이드바에 보이도록 위쪽 폴더를 펼칩니다.
            .onChange(of: viewModel.currentPath, initial: true) { _, path in
                expandedFolders.formUnion(BreadcrumbSegment.trail(for: path).dropLast().map(\.path))
            }
        } detail: {
            tabContent(selectedTab)
                // 탭마다 화면을 새로 만들어, 앞 탭에서 열어 둔 화면이 따라오지 않게 합니다.
                .id("\(selectedTab)-\(detailResetToken)")
                .environment(\.horizontalSizeClass, .regular)
        }
    }
}

struct BrowserPlaceholderView: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        }
        .navigationTitle(title)
    }
}

/// 속성 시트가 보여 줄 항목입니다.
struct BrowserInspectorRequest: Identifiable {
    var items: [VaultBrowserItem]

    var id: String {
        items.map(\.id).joined(separator: ",")
    }
}

/// 속성 시트입니다. 선택 항목 수, 하위 포함 총
/// 파일·폴더·바이트, 종류별 분포, 색인 기준 시각과 항목별
/// 최근 다운로드 위치를 보여줍니다. (PRD 5.2)
struct BrowserInspectorView: View {
    let viewModel: BrowserViewModel
    let items: [VaultBrowserItem]
    /// 기기 색인에서 하위까지 센 합계입니다. 색인에 없는 항목이 있으면 `nil`입니다.
    @State private var indexedSummary: BrowserSelectionSummary?

    private var summary: BrowserSelectionSummary {
        indexedSummary ?? viewModel.selectionSummary(of: items)
    }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView {
                    Label("선택한 항목 없음", systemImage: "info.circle")
                } description: {
                    Text("파일이나 폴더를 선택하면 속성이 여기에 표시돼요.")
                }
            } else {
                VaultList {
                    summarySection
                    kindDistributionSection
                    if items.count == 1, let item = items.first {
                        itemSection(item)
                    }
                    downloadSection
                }
            }
        }
        .navigationTitle("속성")
        .task {
            let ids = items.map(\.id)
            let counted = await viewModel.actions.selectionSummary(ids)
            if !Task.isCancelled, counted?.selectedItemCount == ids.count {
                indexedSummary = counted
            }
        }
    }

    private var summarySection: some View {
        Section("선택") {
            LabeledContent("선택한 항목", value: "\(summary.selectedItemCount)개")
            LabeledContent("파일 (하위 포함)", value: "\(summary.fileCount)개")
            LabeledContent("폴더 (하위 포함)", value: "\(summary.folderCount)개")
            LabeledContent(
                "총 크기",
                value: ByteCountFormatter.string(
                    fromByteCount: summary.totalBytes,
                    countStyle: .file
                )
            )
            if let indexAsOf = summary.indexAsOf {
                LabeledContent(
                    "색인 기준 시각",
                    value: indexAsOf.formatted(date: .abbreviated, time: .shortened)
                )
            } else {
                LabeledContent("색인 기준 시각", value: "색인 정보 없음")
                if summary.folderCount > 0 {
                    Text("전체 이름을 모으는 중이라 하위 항목은 일부만 셌어요.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var kindDistributionSection: some View {
        Section("종류별 분포") {
            ForEach(summary.kindDistribution, id: \.kind) { entry in
                LabeledContent {
                    Text("\(entry.count)개")
                } label: {
                    Label(entry.kind.koreanTitle, systemImage: entry.kind.systemImage)
                        .foregroundStyle(entry.kind.tintColor)
                }
            }
        }
    }

    private func itemSection(_ item: VaultBrowserItem) -> some View {
        Section("항목") {
            LabeledContent("이름", value: item.name)
            LabeledContent("종류", value: item.kind.koreanTitle)
            LabeledContent("위치", value: item.path)
            if !item.isDirectory {
                LabeledContent(
                    "크기",
                    value: ByteCountFormatter.string(
                        fromByteCount: item.size,
                        countStyle: .file
                    )
                )
            }
            if let modifiedAt = item.modifiedAt {
                LabeledContent(
                    "수정일",
                    value: modifiedAt.formatted(date: .abbreviated, time: .shortened)
                )
            }
        }
    }

    /// 항목별 최근 다운로드 위치와 바로 열기입니다.
    @ViewBuilder
    private var downloadSection: some View {
        let records = items.compactMap { item in
            viewModel.recentDownload(for: item).map { (item: item, record: $0) }
        }
        if !records.isEmpty {
            Section("최근 다운로드 위치") {
                ForEach(records.indices, id: \.self) { index in
                    let entry = records[index]
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.item.name)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(entry.record.locationDisplay)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(
                            entry.record.downloadedAt.formatted(
                                date: .abbreviated,
                                time: .shortened
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if entry.record.canOpen {
                            Button {
                                Task {
                                    await viewModel.openRecentDownload(for: entry.item)
                                }
                            } label: {
                                Label("바로 열기", systemImage: "arrow.up.forward.app")
                            }
                            .font(.subheadline)
                            .accessibilityLabel("\(entry.item.name) 다운로드 위치 열기")
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
        }
    }
}
