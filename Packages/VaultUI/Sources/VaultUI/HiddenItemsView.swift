import SwiftUI
import VaultCore

/// 숨긴 파일과 폴더를 보는 화면입니다. 들어올 때마다 본인 확인을 거치고, 화면이나 앱을 떠나면 다시 잠급니다.
struct HiddenItemsView: View {
    @Bindable var viewModel: BrowserViewModel
    @Bindable var mediaViewModel: MediaViewModel
    let onOpenMusic: () -> Void

    @State private var isUnlocked = false
    @State private var isAuthenticating = false
    @State private var lockMessage: String?
    /// 들어간 폴더들입니다. 보관함 탭의 이동 기록에 남지 않게 이 화면 안에서만 엽니다.
    @State private var openedPaths: [String] = []
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var showsUnhideAll = false
    @State private var showsMediaViewer = false
    @State private var gridWidth: CGFloat = 0
    @Namespace private var viewerTransition
    @Environment(\.scenePhase) private var scenePhase

    private var items: [VaultBrowserItem] {
        openedPaths.last.map { viewModel.children(of: $0) } ?? Array(viewModel.hiddenItems.values)
    }

    var body: some View {
        Group {
            if isUnlocked {
                content(groups: BrowserSorter.grouped(items, preferences: viewModel.preferences))
            } else {
                lockedContent
            }
        }
        // minWidth가 없으면 넓어진 격자가 이 틀까지 넓혀, 회전한 뒤 폭을 다시 못 줄입니다.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .vaultBackground()
        .contentMargins(.bottom, mediaViewModel.music.currentItem == nil ? 0 : 72, for: .scrollContent)
        .navigationTitle(openedPaths.last.map { VaultPath.lastComponent(of: $0) } ?? "숨김 파일")
        .navigationBarBackButtonHidden(isSelecting || !openedPaths.isEmpty)
        .toolbar { toolbarContent }
        .task { await unlock() }
        .onDisappear {
            if !showsMediaViewer {
                lock()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background else { return }
            lock()
            // 재생 중인 영상은 백그라운드 재생과 PiP가 이어지게 둡니다.
            if !mediaViewModel.isPlaying {
                showsMediaViewer = false
            }
        }
        .fullScreenCover(isPresented: $showsMediaViewer, onDismiss: { mediaViewModel.viewerDidDismiss() }, content: {
            NavigationStack {
                MediaViewerView(viewModel: mediaViewModel) {
                    showsMediaViewer = false
                }
            }
            .viewerZoom(for: mediaViewModel, in: viewerTransition)
        })
        .alert("모두 숨김 해제할까요?", isPresented: $showsUnhideAll) {
            Button("모두 숨김 해제") { unhide(Set(viewModel.hiddenItems.keys)) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("\(viewModel.hiddenItems.count)개 항목이 원래 폴더에 다시 보여요.")
        }
    }

    // MARK: - 잠금

    private var lockedContent: some View {
        ContentUnavailableView {
            Label("숨김 파일이 잠겨 있어요", systemImage: "lock.fill")
        } description: {
            Text(lockMessage ?? "Face ID, Touch ID나 기기의 숫자 암호로 볼 수 있어요.")
        } actions: {
            Button("잠금 풀기") {
                Task { await unlock() }
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(CloudVaultDesignTokens.onAccent)
            .disabled(isAuthenticating)
        }
    }

    private func unlock() async {
        guard !isUnlocked, !isAuthenticating else {
            return
        }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            isUnlocked = try await viewModel.actions.authenticate("숨긴 파일을 보려면 본인 확인이 필요해요.")
            lockMessage = isUnlocked ? nil : "본인 확인에 실패했어요. 다시 시도해 주세요."
        } catch is CancellationError {
            lockMessage = "본인 확인을 취소했어요."
        } catch {
            lockMessage = (error as? LocalizedError)?.errorDescription ?? "본인 확인에 실패했어요. 다시 시도해 주세요."
        }
        await viewModel.refreshHiddenItems()
    }

    private func lock() {
        isUnlocked = false
        openedPaths = []
        showsUnhideAll = false
        endSelecting()
    }

    // MARK: - 목록

    @ViewBuilder
    private func content(groups: [BrowserItemGroup]) -> some View {
        if groups.allSatisfy(\.items.isEmpty) {
            emptyContent
        } else if let minimumCellSize = viewModel.preferences.viewMode.iconCellSize {
            let layout = BrowserGridLayout(width: gridWidth, minimumCellSize: minimumCellSize)
            ScrollView {
                LazyVGrid(columns: layout.columns, spacing: BrowserGridLayout.spacing) {
                    sections(groups: groups, cellSize: layout.cellSize)
                }
                .padding(BrowserGridLayout.margin)
            }
        } else {
            VaultList {
                sections(groups: groups, cellSize: nil)
            }
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        if let path = openedPaths.last {
            if viewModel.folderLoadStates[path] == .loading {
                ProgressView("불러오는 중…")
            } else if viewModel.folderLoadStates[path] == .failed {
                ContentUnavailableView {
                    Label("불러오지 못했어요", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("다시 시도") { load(path) }
                }
            } else {
                ContentUnavailableView("빈 폴더", systemImage: "folder")
            }
        } else {
            ContentUnavailableView {
                Label("숨긴 항목이 없어요", systemImage: "eye.slash")
            } description: {
                Text("보관함에서 항목을 길게 누르거나 여러 개 선택해 숨길 수 있어요. 이 기기에서만 숨겨져요.")
            }
        }
    }

    private func sections(groups: [BrowserItemGroup], cellSize: Double?) -> some View {
        let ordered = groups.flatMap(\.items)
        return ForEach(groups) { group in
            Section {
                if !group.isCollapsed {
                    ForEach(group.items) { item in
                        FavoriteEntryView(
                            viewModel: viewModel,
                            entry: FavoriteEntry(item: item),
                            cellSize: cellSize,
                            transition: viewerTransition,
                            isSelected: isSelecting ? selectedIDs.contains(item.id) : nil
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { tap(item, among: ordered) }
                        .contextMenu { itemMenu(item) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(selectedIDs.contains(item.id) ? [.isButton, .isSelected] : .isButton)
                    }
                }
            } header: {
                BrowserGroupHeader(group: group) {
                    viewModel.preferences.toggleGroupCollapsed(group.id)
                }
            }
        }
    }

    // MARK: - 동작

    private func tap(_ item: VaultBrowserItem, among ordered: [VaultBrowserItem]) {
        if isSelecting {
            selectedIDs.formSymmetricDifference([item.id])
        } else if item.isDirectory {
            openedPaths.append(item.path)
            load(item.path)
        } else if item.playsInMusicPlayer {
            mediaViewModel.music.play(item, in: ordered)
            onOpenMusic()
        } else {
            mediaViewModel.open(item: item, in: ordered.filter { !$0.isDirectory && !$0.playsInMusicPlayer })
            showsMediaViewer = true
        }
    }

    private func load(_ path: String) {
        Task { await viewModel.loadFolderDirectly(path: path) }
    }

    /// 숨긴 폴더 안의 항목은 따로 숨긴 것이 아니라 폴더째 해제합니다.
    @ViewBuilder
    private func itemMenu(_ item: VaultBrowserItem) -> some View {
        if openedPaths.isEmpty {
            let targets = isSelecting && selectedIDs.contains(item.id) ? selectedIDs : [item.id]
            Button(menuTitle("숨김 해제", count: targets.count), systemImage: "eye") { unhide(targets) }
            if !isSelecting {
                Button("선택", systemImage: "checkmark.circle") {
                    isSelecting = true
                    selectedIDs = [item.id]
                }
            }
        }
    }

    private func unhide(_ ids: Set<String>) {
        viewModel.unhide(ids: ids)
        endSelecting()
    }

    private func endSelecting() {
        isSelecting = false
        selectedIDs = []
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .cancellationAction) {
                Button("완료", action: endSelecting)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("전체 선택") { selectedIDs = Set(viewModel.hiddenItems.keys) }
                Button("숨김 해제") { unhide(selectedIDs) }
                    .disabled(selectedIDs.isEmpty)
            }
        } else if isUnlocked {
            if !openedPaths.isEmpty {
                ToolbarItem(placement: .cancellationAction) {
                    Button("뒤로", systemImage: "chevron.backward") { openedPaths.removeLast() }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                BrowserViewOptionsMenu(preferences: $viewModel.preferences) {
                    if openedPaths.isEmpty {
                        Button("선택", systemImage: "checkmark.circle") { isSelecting = true }
                            .disabled(viewModel.hiddenItems.isEmpty)
                        Button("모두 숨김 해제", systemImage: "eye") { showsUnhideAll = true }
                            .disabled(viewModel.hiddenItems.isEmpty)
                    }
                }
            }
        }
    }
}
