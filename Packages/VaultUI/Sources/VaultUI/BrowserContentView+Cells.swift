import SwiftUI
import VaultCore

/// 아이콘 셀·메뉴·툴바·토스트입니다.
extension BrowserContentView {
    func itemCell(_ item: VaultBrowserItem, cellSize: Double) -> some View {
        VStack(spacing: 8) {
            folderTileOrIcon(item, cellSize: cellSize)
            Text(item.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if viewModel.selection.isSelected(item.id) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                    .accessibilityLabel("선택됨")
            }
        }
        .frame(width: cellSize)
        .contentShape(Rectangle())
        .onTapGesture { handleTap(item) }
        .onHover { hovering in
            hoveredItem = hovering ? item : nil
        }
        .draggable(item.id)
        .dropDestination(for: String.self) { ids, _ in
            handleDrop(ids: ids, onto: item)
        }
        .contextMenu { itemMenu(item) }
        .accessibilityLabel("\(item.name), \(item.kind.koreanTitle)")
    }

    @ViewBuilder
    func folderTileOrIcon(_ item: VaultBrowserItem, cellSize: Double) -> some View {
        let previews = viewModel.folderPreviewItems(for: item)
        if item.isDirectory, previews.count >= 2 {
            // 폴더 타일 2×2 미리보기입니다. 실제 썸네일은 M6에서 연결합니다.
            LazyVGrid(columns: [GridItem(.fixed(cellSize / 2 - 4)), GridItem(.fixed(cellSize / 2 - 4))], spacing: 4) {
                ForEach(Array(previews.prefix(4))) { preview in
                    Image(systemName: preview.kind.systemImage)
                        .frame(width: cellSize / 2 - 4, height: cellSize / 2 - 4)
                        .background(preview.kind.tintColor.opacity(0.15))
                        .foregroundStyle(preview.kind.tintColor)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                }
            }
        } else {
            itemIcon(item, size: cellSize * 0.55)
        }
    }

    func itemIcon(_ item: VaultBrowserItem, size: Double) -> some View {
        Image(systemName: item.kind.systemImage)
            .font(.system(size: size * 0.8))
            .foregroundStyle(item.kind.tintColor)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    func detailText(_ item: VaultBrowserItem) -> String {
        var parts = [item.kind.koreanTitle]
        if !item.isDirectory {
            parts.append(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
        }
        if let modifiedAt = item.modifiedAt {
            parts.append(modifiedAt.formatted(date: .abbreviated, time: .omitted))
        }
        return parts.joined(separator: " · ")
    }

    func hoverBinding(for item: VaultBrowserItem) -> Binding<VaultBrowserItem?> {
        Binding(
            get: { hoveredItem?.id == item.id ? hoveredItem : nil },
            set: { if $0 == nil { hoveredItem = nil } }
        )
    }

    func hoverPreview(_ item: VaultBrowserItem) -> some View {
        VStack(spacing: 12) {
            itemIcon(item, size: 96)
            Text(item.name)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(detailText(item))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: min(viewModel.hoverPreviewSize, 420))
        .accessibilityLabel("\(item.name) 미리보기")
    }

    @ViewBuilder
    func itemMenu(_ item: VaultBrowserItem) -> some View {
        Button {
            viewModel.toggleFavorite(item)
        } label: {
            Label(
                viewModel.isFavorite(item) ? "즐겨찾기 해제" : "즐겨찾기에 추가",
                systemImage: "star"
            )
        }
        Button {
            renameTarget = item
            renameText = item.name
        } label: {
            Label("이름 바꾸기", systemImage: "pencil")
        }
        Button {
            viewModel.toggleSelection(item)
        } label: {
            Label("선택", systemImage: "checkmark.circle")
        }
        Button(role: .destructive) {
            _ = viewModel.requestDelete(items: [item])
        } label: {
            Label("삭제", systemImage: "trash")
        }
    }

    func handleTap(_ item: VaultBrowserItem) {
        if viewModel.selection.isSelectionMode {
            viewModel.toggleSelection(item)
        } else if item.isDirectory {
            viewModel.open(item)
        } else {
            // 파일은 인앱 미디어 뷰어로 엽니다. 실제 스트리밍·썸네일은
            // MediaActions 실연동이 주입될 때 완성되고, 지금은 목 동작입니다.
            mediaViewModel.open(item: item, in: viewModel.currentItems)
            showsMediaViewer = true
        }
    }

    func handleDrop(ids: [String], onto target: VaultBrowserItem) -> Bool {
        guard target.isDirectory else {
            return false
        }
        let moving = viewModel.allItems.filter { ids.contains($0.id) && $0.id != target.id }
        guard !moving.isEmpty else {
            return false
        }
        Task {
            await viewModel.move(items: moving, to: target.path, policy: .keepBoth)
        }
        return true
    }

    // MARK: - 툴바와 토스트

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("보기", selection: $viewModel.preferences.viewMode) {
                    ForEach(BrowserViewMode.allCases, id: \.self) { mode in
                        Text(mode.koreanTitle).tag(mode)
                    }
                }
                Picker("정렬", selection: $viewModel.preferences.sortField) {
                    ForEach(BrowserSortField.allCases, id: \.self) { field in
                        Text(field.koreanTitle).tag(field)
                    }
                }
                Picker("방향", selection: $viewModel.preferences.sortDirection) {
                    ForEach(BrowserSortDirection.allCases, id: \.self) { direction in
                        Text(direction.koreanTitle).tag(direction)
                    }
                }
                Picker("분류", selection: $viewModel.preferences.groupingField) {
                    ForEach(BrowserGroupingField.allCases, id: \.self) { field in
                        Text(field.koreanTitle).tag(field)
                    }
                }
                Toggle("폴더 미리보기", isOn: $viewModel.preferences.folderPreviewsEnabled)
            } label: {
                Label("보기 옵션", systemImage: "line.3.horizontal.decrease.circle")
            }

            Button {
                searchViewModel.currentFolderPath = viewModel.currentPath
                showsSearch = true
            } label: {
                Label("검색", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("보관함 검색 열기")

            Button {
                showsCreateFolder = true
            } label: {
                Label("새 폴더", systemImage: "folder.badge.plus")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            if viewModel.selection.isSelectionMode {
                Button("전체 선택") {
                    viewModel.selectAllCurrent()
                }
                .keyboardShortcut("a", modifiers: .command)
                Button("선택 완료") {
                    viewModel.endSelection()
                }
            } else {
                Button("선택") {
                    viewModel.selection.isSelectionMode = true
                }
            }

            Button {
                showsInspector.toggle()
            } label: {
                Label("속성", systemImage: "info.circle")
            }
            .keyboardShortcut("i", modifiers: .command)
        }
    }

    @ViewBuilder
    var undoToast: some View {
        if let deletion = viewModel.pendingDeletions.pending.last {
            HStack(spacing: 12) {
                Image(systemName: "trash")
                    .accessibilityHidden(true)
                Text("\(deletion.items.count)개 항목을 삭제할 예정이에요.")
                    .font(.subheadline)
                Button("실행 취소") {
                    viewModel.undoDelete(id: deletion.id)
                }
                .font(.subheadline.weight(.semibold))
                .keyboardShortcut("z", modifiers: .command)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 8)
            .padding(.bottom, 16)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("삭제 예정, 실행 취소할 수 있어요")
        }
    }

    // MARK: - 브레드크럼

    var breadcrumbBar: some View {
        HStack(spacing: 4) {
            Button {
                viewModel.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!viewModel.history.canGoBack)
            .keyboardShortcut("[", modifiers: .command)
            .accessibilityLabel("뒤로")

            Button {
                viewModel.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!viewModel.history.canGoForward)
            .keyboardShortcut("]", modifiers: .command)
            .accessibilityLabel("앞으로")

            Button {
                viewModel.goUp()
            } label: {
                Image(systemName: "arrow.up")
            }
            .disabled(!viewModel.history.canGoUp)
            .keyboardShortcut(.upArrow, modifiers: .command)
            .accessibilityLabel("상위 폴더")

            Button {
                viewModel.goHome()
            } label: {
                Image(systemName: "house")
            }
            .accessibilityLabel("보관함 홈")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(viewModel.breadcrumbs) { segment in
                        Button(segment.title) {
                            viewModel.navigate(to: segment.path)
                        }
                        .buttonStyle(.plain)
                        .font(.subheadline.weight(segment.path == viewModel.currentPath ? .semibold : .regular))
                        .accessibilityLabel("\(segment.title) 폴더로 이동")
                        if segment.path != viewModel.currentPath {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    func itemTitleBlock(_ item: VaultBrowserItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name)
                .lineLimit(1)
            Text(detailText(item))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
