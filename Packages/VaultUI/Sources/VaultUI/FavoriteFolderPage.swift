import SwiftUI
import VaultCore

/// 즐겨찾기 폴더 한 곳의 화면입니다. 맨 위는 `folderID`가 `nil`입니다.
struct FavoriteFolderPage: View {
    @Bindable var viewModel: BrowserViewModel
    let folderID: String?
    let transition: Namespace.ID
    let bottomMargin: CGFloat
    let onOpen: (FavoriteEntry, [FavoriteEntry]) -> Void
    let onShowOriginal: (FavoriteEntry) -> Void

    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var moving: FavoriteMoveRequest?
    @State private var removing: [FavoriteEntry] = []
    @State private var missing: FavoriteEntry?
    @State private var renamingFolderID: String?
    @State private var showsNaming = false
    @State private var showsRemoving = false
    @State private var showsMissing = false
    @State private var folderName = ""
    @State private var gridWidth: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var entries: [FavoriteEntry] {
        viewModel.favoriteEntries(in: folderID)
    }

    var body: some View {
        let entries = entries
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = BrowserSorter.grouped(entries.map(\.item), preferences: viewModel.favoritePreferences)
        content(groups: groups, byID: byID)
            // minWidth가 없으면 넓어진 격자가 이 틀까지 넓혀, 회전한 뒤 폭을 다시 못 줄입니다.
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(backSwipeGesture)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .vaultBackground()
            .contentMargins(.bottom, bottomMargin, for: .scrollContent)
            .navigationTitle(folderID.flatMap { viewModel.favorites.folder(id: $0)?.name } ?? "즐겨찾기")
            .navigationBarBackButtonHidden(isSelecting)
            .toolbar { toolbarContent(entries: entries) }
            .sheet(item: $moving) { request in
                FavoriteMovePicker(viewModel: viewModel, entries: request.entries, currentFolderID: folderID) {
                    endSelecting()
                }
            }
            .alert(renamingFolderID == nil ? "새 즐겨찾기 폴더" : "폴더 이름 바꾸기", isPresented: $showsNaming) {
                TextField("폴더 이름", text: $folderName)
                Button("취소", role: .cancel) {}
                Button(renamingFolderID == nil ? "만들기" : "바꾸기", action: saveName)
            }
            .confirmationDialog(
                "즐겨찾기에서 뺄까요?",
                isPresented: $showsRemoving,
                titleVisibility: .visible
            ) {
                Button("즐겨찾기에서 빼기", role: .destructive) {
                    viewModel.removeFavorites(removing)
                    endSelecting()
                }
            } message: {
                Text("폴더 안에 넣어 둔 등록도 함께 빠져요. 보관함의 파일은 그대로 있어요.")
            }
            .confirmationDialog(
                "보관함에서 찾을 수 없어요",
                isPresented: $showsMissing,
                titleVisibility: .visible
            ) {
                Button("즐겨찾기에서 빼기", role: .destructive) {
                    viewModel.removeFavorites([missing].compactMap(\.self))
                }
            } message: {
                Text("지웠거나 다른 곳에서 바뀐 항목일 수 있어요.")
            }
    }

    /// 보관함과 같이 화면 어디서든 오른쪽으로 쓸면 이전 폴더로 갑니다.
    private var backSwipeGesture: BackSwipeGesture {
        BackSwipeGesture(
            isEnabled: horizontalSizeClass == .compact && folderID != nil && !isSelecting,
            startsAtEdge: viewModel.favoritePreferences.viewMode == .list,
            onMove: { _ in },
            onEnd: { goesBack, _ in
                if goesBack {
                    dismiss()
                }
            }
        )
    }

    @ViewBuilder
    private func content(groups: [BrowserItemGroup], byID: [String: FavoriteEntry]) -> some View {
        if byID.isEmpty {
            ContentUnavailableView {
                Label(folderID == nil ? "즐겨찾기가 비어 있어요" : "빈 즐겨찾기 폴더", systemImage: "star")
            } description: {
                Text("보관함에서 항목을 길게 눌러 즐겨찾기에 추가해 보세요. 이 기기에만 저장돼요.")
            }
        } else if let minimumCellSize = viewModel.favoritePreferences.viewMode.iconCellSize {
            let layout = BrowserGridLayout(width: gridWidth, minimumCellSize: minimumCellSize)
            ScrollView {
                LazyVGrid(columns: layout.columns, spacing: BrowserGridLayout.spacing) {
                    sections(groups: groups, byID: byID) { entryView($0, cellSize: layout.cellSize) }
                }
                .padding(BrowserGridLayout.margin)
            }
        } else {
            VaultList {
                sections(groups: groups, byID: byID) { entryView($0, cellSize: nil) }
            }
        }
    }

    private func entryView(_ entry: FavoriteEntry, cellSize: Double?) -> some View {
        FavoriteEntryView(
            viewModel: viewModel,
            entry: entry,
            cellSize: cellSize,
            transition: transition,
            isSelected: isSelecting ? selectedIDs.contains(entry.id) : nil
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelecting {
                Button("빼기", systemImage: "star.slash") { remove([entry]) }
                    .tint(.red)
                Button("옮기기", systemImage: "folder") { moving = FavoriteMoveRequest(entries: [entry]) }
            }
        }
    }

    private func sections(
        groups: [BrowserItemGroup],
        byID: [String: FavoriteEntry],
        @ViewBuilder cell: @escaping (FavoriteEntry) -> some View
    ) -> some View {
        let ordered = groups.flatMap(\.items).compactMap { byID[$0.id] }
        return ForEach(groups) { group in
            Section {
                if !group.isCollapsed {
                    ForEach(group.items.compactMap { byID[$0.id] }) { entry in
                        cell(entry)
                            .contentShape(Rectangle())
                            .opacity(entry.isMissing ? 0.45 : 1)
                            .onTapGesture { tap(entry, among: ordered) }
                            .browserDragAndDrop(itemID: entry.id, isEnabled: !isSelecting) { ids in
                                drop(ids: ids, onto: entry, byID: byID)
                            }
                            .contextMenu { entryMenu(entry) }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(selectedIDs.contains(entry.id) ? [.isButton, .isSelected] : .isButton)
                    }
                }
            } header: {
                BrowserGroupHeader(group: group) {
                    viewModel.favoritePreferences.toggleGroupCollapsed(group.id)
                }
            }
        }
    }

    // MARK: - 동작

    private func tap(_ entry: FavoriteEntry, among ordered: [FavoriteEntry]) {
        if isSelecting {
            selectedIDs.formSymmetricDifference([entry.id])
        } else if entry.isMissing {
            missing = entry
            showsMissing = true
        } else {
            onOpen(entry, ordered)
        }
    }

    private func drop(ids: [String], onto target: FavoriteEntry, byID: [String: FavoriteEntry]) -> Bool {
        let dropped = ids.compactMap { byID[$0] }.filter { $0.id != target.id }
        guard let destinationID = target.folderID, !dropped.isEmpty else {
            return false
        }
        viewModel.moveFavorites(dropped, toFolder: destinationID)
        return true
    }

    /// 누른 칸이 선택에 들어 있으면 선택 전체, 아니면 그 칸 하나가 대상입니다.
    private func menuTargets(for entry: FavoriteEntry) -> [FavoriteEntry] {
        isSelecting && selectedIDs.contains(entry.id) ? entries.filter { selectedIDs.contains($0.id) } : [entry]
    }

    @ViewBuilder
    private func entryMenu(_ entry: FavoriteEntry) -> some View {
        let count = isSelecting && selectedIDs.contains(entry.id) ? selectedIDs.count : 1
        // 이름 바꾸기와 원래 위치로 가기는 한 칸에만 쓸 수 있습니다.
        if count == 1, let folderID = entry.folderID {
            Button("이름 바꾸기", systemImage: "pencil") {
                folderName = entry.item.name
                renamingFolderID = folderID
                showsNaming = true
            }
        } else if count == 1, !entry.isMissing {
            Button("원래 위치로 가기", systemImage: "arrow.turn.down.right") { onShowOriginal(entry) }
        }
        Button(menuTitle("다른 즐겨찾기 폴더로…", count: count), systemImage: "folder") {
            moving = FavoriteMoveRequest(entries: menuTargets(for: entry))
        }
        Button(menuTitle("즐겨찾기에서 빼기", count: count), systemImage: "star.slash", role: .destructive) {
            remove(menuTargets(for: entry))
        }
    }

    /// 안에 든 것이 있는 폴더를 뺄 때만 한 번 더 묻습니다.
    private func remove(_ entries: [FavoriteEntry]) {
        let hasContents = entries.compactMap(\.folderID).contains { !viewModel.favoriteEntries(in: $0).isEmpty }
        if hasContents {
            removing = entries
            showsRemoving = true
        } else {
            viewModel.removeFavorites(entries)
            endSelecting()
        }
    }

    @ToolbarContentBuilder
    private func toolbarContent(entries: [FavoriteEntry]) -> some ToolbarContent {
        if isSelecting {
            let selected = entries.filter { selectedIDs.contains($0.id) }
            ToolbarItem(placement: .cancellationAction) {
                Button("완료", action: endSelecting)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("전체 선택") { selectedIDs = Set(entries.map(\.id)) }
                Button("옮기기", systemImage: "folder") { moving = FavoriteMoveRequest(entries: selected) }
                    .disabled(selected.isEmpty)
                Button("즐겨찾기에서 빼기", systemImage: "star.slash") { remove(selected) }
                    .disabled(selected.isEmpty)
            }
        } else {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("새 즐겨찾기 폴더", systemImage: "plus") {
                    folderName = ""
                    renamingFolderID = nil
                    showsNaming = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                BrowserViewOptionsMenu(preferences: $viewModel.favoritePreferences) {
                    Button("선택", systemImage: "checkmark.circle") { isSelecting = true }
                        .disabled(entries.isEmpty)
                }
            }
        }
    }

    private func endSelecting() {
        isSelecting = false
        selectedIDs = []
    }

    private func saveName() {
        if let renamingFolderID {
            viewModel.renameFavoriteFolder(id: renamingFolderID, to: folderName)
        } else {
            viewModel.createFavoriteFolder(named: folderName, parentID: folderID)
        }
    }
}
