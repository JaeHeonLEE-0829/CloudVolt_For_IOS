import SwiftUI
import VaultCore

/// 현재 폴더 내용입니다. 목록/아이콘, 분류 헤더, 다중 선택, Undo 토스트를 담습니다.
struct BrowserContentView: View {
    @Bindable var viewModel: BrowserViewModel
    @Bindable var searchViewModel: SearchViewModel
    @Binding var showsInspector: Bool
    var onJump: (SearchJumpTarget) -> Void

    @State var searchText = ""
    @State var newFolderName = ""
    @State var showsCreateFolder = false
    @State var renameTarget: VaultBrowserItem?
    @State var renameText = ""
    @State var hoveredItem: VaultBrowserItem?
    @State var showsSearch = false
    @State var mediaViewModel = MediaViewModel()
    @State var showsMediaViewer = false

    var body: some View {
        VStack(spacing: 0) {
            breadcrumbBar
            Divider()
            content
        }
        .navigationTitle(VaultPath.lastComponent(of: viewModel.currentPath))
        .searchable(text: $searchText, prompt: "현재 폴더에서 찾기")
        .toolbar { toolbarContent }
        .overlay(alignment: .bottom) { undoToast }
        .fullScreenCover(isPresented: $showsMediaViewer) {
            NavigationStack {
                MediaViewerView(viewModel: mediaViewModel) {
                    showsMediaViewer = false
                }
            }
        }
        .sheet(isPresented: $showsSearch) {
            NavigationStack {
                VaultSearchView(viewModel: searchViewModel, onJump: onJump)
            }
        }
        .alert("새 폴더", isPresented: $showsCreateFolder) {
            TextField("폴더 이름", text: $newFolderName)
            Button("취소", role: .cancel) { newFolderName = "" }
            Button("만들기") {
                let name = newFolderName
                newFolderName = ""
                Task { await viewModel.createFolder(named: name) }
            }
        }
        .alert("이름 바꾸기", isPresented: renamePresented) {
            TextField("새 이름", text: $renameText)
            Button("취소", role: .cancel) { renameTarget = nil }
            Button("바꾸기") {
                if let target = renameTarget {
                    let name = renameText
                    renameTarget = nil
                    Task { await viewModel.rename(target, to: name) }
                }
            }
        }
        .alert("문제가 생겼어요", isPresented: errorPresented) {
            Button("확인") { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    var renamePresented: Binding<Bool> {
        Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )
    }

    var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )
    }

    var filteredGroups: [BrowserItemGroup] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            return viewModel.groups
        }
        return viewModel.groups.map { group in
            BrowserItemGroup(
                id: group.id,
                title: group.title,
                items: group.items.filter { $0.name.localizedCaseInsensitiveContains(query) },
                isCollapsed: group.isCollapsed
            )
        }.filter { !$0.items.isEmpty }
    }

    // MARK: - 내용

    @ViewBuilder
    var content: some View {
        if filteredGroups.allSatisfy(\.items.isEmpty) {
            ContentUnavailableView {
                Label("빈 폴더", systemImage: "folder")
            } description: {
                Text("이 폴더에는 아직 항목이 없어요.")
            }
        } else if viewModel.preferences.viewMode == .list {
            listContent
        } else {
            gridContent
        }
    }

    var listContent: some View {
        List {
            ForEach(filteredGroups) { group in
                Section {
                    if !group.isCollapsed {
                        ForEach(group.items) { item in
                            itemRow(item)
                        }
                    }
                } header: {
                    groupHeader(group)
                }
            }
        }
        .listStyle(.plain)
    }

    var gridContent: some View {
        let cellSize = viewModel.preferences.viewMode.iconCellSize ?? 96
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(filteredGroups) { group in
                    groupHeader(group)
                    if !group.isCollapsed {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: cellSize), spacing: 16)],
                            spacing: 16
                        ) {
                            ForEach(group.items) { item in
                                itemCell(item, cellSize: cellSize)
                            }
                        }
                    }
                }
            }
            .padding()
        }
    }

    @ViewBuilder
    func groupHeader(_ group: BrowserItemGroup) -> some View {
        if !group.title.isEmpty {
            Button {
                viewModel.preferences.toggleGroupCollapsed(group.id)
            } label: {
                HStack {
                    Text(group.title)
                        .font(.headline)
                    Image(systemName: group.isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption)
                    Spacer()
                    Text("\(group.items.count)개")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.title) 그룹 \(group.isCollapsed ? "펼치기" : "접기")")
        }
    }

    func itemRow(_ item: VaultBrowserItem) -> some View {
        HStack(spacing: 12) {
            if viewModel.selection.isSelectionMode {
                Image(systemName: viewModel.selection.isSelected(item.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                    .accessibilityHidden(true)
            }
            itemIcon(item, size: 32)
            itemTitleBlock(item)
            Spacer()
            if viewModel.isFavorite(item) {
                Image(systemName: "star.fill")
                    .foregroundStyle(CloudVaultDesignTokens.favoriteStar)
                    .accessibilityLabel("즐겨찾기")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { handleTap(item) }
        .onHover { hovering in
            hoveredItem = hovering ? item : nil
        }
        .popover(item: hoverBinding(for: item)) { hovered in
            hoverPreview(hovered)
        }
        .draggable(item.id)
        .dropDestination(for: String.self) { ids, _ in
            handleDrop(ids: ids, onto: item)
        }
        .contextMenu { itemMenu(item) }
        .swipeActions(edge: .leading) {
            Button {
                viewModel.toggleFavorite(item)
            } label: {
                Label("즐겨찾기", systemImage: "star")
            }
            .tint(CloudVaultDesignTokens.favoriteStar)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                _ = viewModel.requestDelete(items: [item])
            } label: {
                Label("삭제", systemImage: "trash")
            }
        }
        .accessibilityLabel("\(item.name), \(item.kind.koreanTitle)")
        .accessibilityHint(item.isDirectory ? "두 번 탭하면 폴더가 열려요" : "두 번 탭하면 선택돼요")
    }
}
