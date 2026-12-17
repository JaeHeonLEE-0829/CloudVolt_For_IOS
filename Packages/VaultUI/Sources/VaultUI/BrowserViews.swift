import SwiftUI
import UIKit
import VaultCore

/// 보관함 탐색기 루트입니다. iPhone은 4탭, iPad는 3컬럼으로 적응합니다.
public struct VaultBrowserRootView: View {
    @State private var viewModel: BrowserViewModel
    @State private var searchViewModel: SearchViewModel
    @State private var trashViewModel: TrashViewModel
    @State private var transferViewModel: TransferViewModel
    @State private var mediaViewModel: MediaViewModel
    @State private var safetyViewModel: SafetyViewModel
    @State private var selectedTab: BrowserTab = .vault
    @State private var showsInspector = false
    @State private var showsMusic = false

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
        .sheet(isPresented: $showsMusic) {
            NowPlayingView(player: mediaViewModel.music)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .animation(.easeInOut(duration: 0.2), value: transferViewModel.miniBarState.isVisible)
        .animation(.easeInOut(duration: 0.2), value: mediaViewModel.music.currentItem == nil)
        .onChange(of: selectedTab) { _, tab in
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
        }
    }

    private var vaultView: some View {
        BrowserContentView(
            viewModel: viewModel,
            mediaViewModel: mediaViewModel,
            showsInspector: $showsInspector,
            activeTransferCount: transferViewModel.hasActiveTransfers ? transferViewModel.remainingItemCount : 0,
            onSearch: { selectedTab = .search },
            onShowTransfers: { selectedTab = .transfers },
            onOpenMusic: { showsMusic = true }
        )
    }

    private var favoritesView: some View {
        FavoritesView(
            viewModel: viewModel,
            mediaViewModel: mediaViewModel,
            onOpenFolder: { path in
                selectedTab = .vault
                viewModel.navigate(to: path)
            },
            onJump: handleJump,
            onOpenMusic: { showsMusic = true }
        )
    }

    private var compactTabs: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                vaultView
            }
            .tabItem {
                Label(BrowserTab.vault.koreanTitle, systemImage: BrowserTab.vault.systemImage)
            }
            .tag(BrowserTab.vault)

            favoritesView
                .tabItem {
                    Label(BrowserTab.favorites.koreanTitle, systemImage: BrowserTab.favorites.systemImage)
                }
                .tag(BrowserTab.favorites)

            NavigationStack {
                TransferListView(viewModel: transferViewModel)
            }
            .tabItem {
                Label(BrowserTab.transfers.koreanTitle, systemImage: BrowserTab.transfers.systemImage)
            }
            .tag(BrowserTab.transfers)

            NavigationStack {
                VaultSearchView(viewModel: searchViewModel, onJump: handleJump)
            }
            .tabItem {
                Label(BrowserTab.search.koreanTitle, systemImage: BrowserTab.search.systemImage)
            }
            .tag(BrowserTab.search)

            NavigationStack {
                VaultMoreView(
                    trashViewModel: trashViewModel,
                    safetyViewModel: safetyViewModel,
                    browserViewModel: viewModel,
                    playbackCacheActions: playbackCacheActions
                )
            }
            .tabItem {
                Label(BrowserTab.more.koreanTitle, systemImage: BrowserTab.more.systemImage)
            }
            .tag(BrowserTab.more)
        }
    }

    private var regularSplitView: some View {
        NavigationSplitView {
            List(
                selection: Binding(
                    get: { selectedTab },
                    set: { newValue in
                        if let newValue {
                            selectedTab = newValue
                        }
                    }
                )
            ) {
                Section("보관함") {
                    ForEach(viewModel.folderTree) { folder in
                        Button {
                            selectedTab = .vault
                            viewModel.navigate(to: folder.path)
                        } label: {
                            Label(folder.name, systemImage: "folder")
                        }
                        .accessibilityLabel("\(folder.name) 폴더 열기")
                    }
                }
                Section {
                    ForEach(BrowserTab.allCases, id: \.self) { tab in
                        Label(tab.koreanTitle, systemImage: tab.systemImage)
                            .tag(tab)
                    }
                }
            }
            .navigationTitle("CloudVault")
        } content: {
            switch selectedTab {
            case .vault:
                vaultView
            case .favorites:
                favoritesView
            case .transfers:
                TransferListView(viewModel: transferViewModel)
            case .search:
                VaultSearchView(viewModel: searchViewModel, onJump: handleJump)
            case .more:
                VaultMoreView(
                    trashViewModel: trashViewModel,
                    safetyViewModel: safetyViewModel,
                    browserViewModel: viewModel,
                    playbackCacheActions: playbackCacheActions
                )
            }
        } detail: {
            BrowserInspectorView(viewModel: viewModel)
        }
        .inspector(isPresented: $showsInspector) {
            BrowserInspectorView(viewModel: viewModel)
                .inspectorColumnWidth(min: 240, ideal: 300, max: 420)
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

/// 속성 시트/인스펙터입니다. 선택 항목 수, 하위 포함 총
/// 파일·폴더·바이트, 종류별 분포, 색인 기준 시각과 항목별
/// 최근 다운로드 위치를 보여줍니다. (PRD 5.2)
struct BrowserInspectorView: View {
    @Bindable var viewModel: BrowserViewModel
    /// 기기 색인에서 하위까지 센 합계입니다. 색인에 없는 항목이 있으면 `nil`입니다.
    @State private var indexedSummary: BrowserSelectionSummary?

    private var summary: BrowserSelectionSummary {
        indexedSummary ?? viewModel.selectionSummary
    }

    var body: some View {
        Group {
            if viewModel.selectedItems.isEmpty {
                ContentUnavailableView {
                    Label("선택한 항목 없음", systemImage: "info.circle")
                } description: {
                    Text("파일이나 폴더를 선택하면 속성이 여기에 표시돼요.")
                }
            } else {
                VaultList {
                    summarySection
                    kindDistributionSection
                    if viewModel.selectedItems.count == 1, let item = viewModel.selectedItems.first {
                        itemSection(item)
                    }
                    downloadSection
                }
            }
        }
        .navigationTitle("속성")
        .task(id: viewModel.selection.selectedIDs) {
            indexedSummary = nil
            let ids = Array(viewModel.selection.selectedIDs)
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
        let records = viewModel.selectedItems.compactMap { item in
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
