// swiftlint:disable function_body_length
import SwiftUI
import VaultCore

/// 아이콘 셀·메뉴·툴바·토스트입니다.
extension BrowserContentView {
    func itemRow(_ item: VaultBrowserItem) -> some View {
        HStack(spacing: 12) {
            if viewModel.selection.isSelectionMode {
                Image(systemName: viewModel.selection.isSelected(item.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                    .accessibilityHidden(true)
            }
            rowLeadingIcon(item)
            itemTitleBlock(item)
            Spacer(minLength: 0)
            if viewModel.recentDownload(for: item) != nil {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("최근 다운로드 위치 있음")
            }
            if viewModel.isFavorite(item) {
                Image(systemName: "star.fill")
                    .foregroundStyle(CloudVaultDesignTokens.favoriteStar)
                    .accessibilityLabel("즐겨찾기")
            }
            if item.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .background { frameReporter(for: item) }
        .onTapGesture { handleTap(item) }
        .onHover { hovering in
            updateHover(item, hovering: hovering)
        }
        .popover(item: hoverBinding(for: item)) { hovered in
            hoverPreview(hovered)
        }
        // 이슈 #24: 선택 모드에서는 끌어서 옮기기와 밀어서 삭제를 끕니다.
        // 드래그 범위 선택과 겹쳐 다른 폴더로 옮기거나 지울 수 있었습니다.
        .browserDragAndDrop(
            itemID: item.id,
            isEnabled: !viewModel.selection.isSelectionMode
        ) { ids in
            handleDrop(ids: ids, onto: item)
        }
        .contextMenu { itemMenu(item) }
        .swipeActions(edge: .leading) {
            if !viewModel.selection.isSelectionMode {
                Button {
                    viewModel.toggleFavorite(item)
                } label: {
                    Label("즐겨찾기", systemImage: "star")
                }
                .tint(CloudVaultDesignTokens.favoriteStar)
            }
        }
        // 끝까지 밀어도 바로 지우지 않고, 버튼을 눌러도 확인 창을 거칩니다.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !viewModel.selection.isSelectionMode {
                Button(role: .destructive) {
                    viewModel.askToDelete(items: [item])
                } label: {
                    Label("삭제", systemImage: "trash")
                }
                .tint(.red)
            }
        }
        .accessibilityLabel("\(item.name), \(item.kind.koreanTitle)")
        .accessibilityHint(
            viewModel.selection.isSelectionMode
                ? "두 번 탭하면 선택하거나 선택을 해제해요"
                : item.isDirectory ? "두 번 탭하면 폴더가 열려요" : "두 번 탭하면 파일이 열려요"
        )
        .accessibilityAddTraits(viewModel.selection.isSelected(item.id) ? .isSelected : [])
    }

    func itemCell(_ item: VaultBrowserItem, cellSize: Double) -> some View {
        VStack(spacing: 8) {
            folderTileOrIcon(item, cellSize: cellSize)
                // 그림이 늦게 도착해도 줄 높이가 바뀌지 않아야 스크롤 위치가 밀리지 않습니다.
                .frame(width: cellSize, height: cellSize)
                // 선택 표시는 그림 위에 겹쳐, 고를 때 줄이 밀리지 않게 합니다.
                .overlay(alignment: .topTrailing) {
                    if viewModel.selection.isSelectionMode {
                        Image(systemName: viewModel.selection.isSelected(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                            .background(.background, in: Circle())
                            .padding(4)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if viewModel.recentDownload(for: item) != nil {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(6)
                            .accessibilityLabel("최근 다운로드 위치 있음")
                    }
                }
            // 작은 칸에서는 사진과 영상을 이름 없이 이어서 보여 줍니다.
            if viewModel.preferences.viewMode != .iconsMedium || (item.kind != .image && item.kind != .video) {
                Text(item.name)
                    .font(.footnote)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(width: cellSize)
        .contentShape(Rectangle())
        .background { frameReporter(for: item) }
        .onTapGesture { handleTap(item) }
        .onHover { hovering in
            updateHover(item, hovering: hovering)
        }
        .popover(item: hoverBinding(for: item)) { hovered in
            hoverPreview(hovered)
        }
        .browserDragAndDrop(
            itemID: item.id,
            isEnabled: !viewModel.selection.isSelectionMode
        ) { ids in
            handleDrop(ids: ids, onto: item)
        }
        .contextMenu { itemMenu(item) }
        .accessibilityLabel("\(item.name), \(item.kind.koreanTitle)")
        .accessibilityAddTraits(viewModel.selection.isSelected(item.id) ? .isSelected : [])
    }

    @ViewBuilder
    func folderTileOrIcon(_ item: VaultBrowserItem, cellSize: Double) -> some View {
        if item.isDirectory {
            BrowserFolderTileView(viewModel: viewModel, folder: item, cellSize: cellSize)
        } else if item.hasThumbnail {
            BrowserThumbnailView(
                viewModel: viewModel,
                item: item,
                size: cellSize
            )
            .matchedTransitionSource(id: item.id, in: viewerTransition)
            .accessibilityHidden(true)
        } else {
            BrowserItemIcon(kind: item.kind, size: cellSize)
                .matchedTransitionSource(id: item.id, in: viewerTransition)
        }
    }

    /// 목록 보기 줄 맨 앞 그림입니다. 사진·동영상은 썸네일을 보여 주고,
    /// 나머지와 썸네일을 못 만든 항목은 종류 아이콘으로 둡니다.
    ///
    /// 아이콘 보기와 같은 픽셀 크기(256)를 써서 한 번 만든 썸네일을
    /// 두 보기가 함께 씁니다.
    @ViewBuilder
    func rowLeadingIcon(_ item: VaultBrowserItem) -> some View {
        if item.hasThumbnail {
            BrowserThumbnailView(viewModel: viewModel, item: item, size: 44)
                .matchedTransitionSource(id: item.id, in: viewerTransition)
                .accessibilityHidden(true)
        } else {
            BrowserItemIcon(kind: item.kind, size: 44)
                .matchedTransitionSource(id: item.id, in: viewerTransition)
        }
    }

    func hoverBinding(for item: VaultBrowserItem) -> Binding<VaultBrowserItem?> {
        Binding(
            get: { hoveredItem?.id == item.id ? hoveredItem : nil },
            set: { if $0 == nil { hoveredItem = nil } }
        )
    }

    /// iPad 트랙패드 호버입니다. 스쳐 지나갈 때 팝오버가 깜빡이지
    /// 않도록 잠깐 머문 뒤에만 미리보기를 띄웁니다.
    func updateHover(_ item: VaultBrowserItem, hovering: Bool) {
        hoverTask?.cancel()
        guard hovering, !viewModel.selection.isSelectionMode else {
            if hoveredItem?.id == item.id {
                hoveredItem = nil
            }
            return
        }
        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else {
                return
            }
            hoveredItem = item
        }
    }

    func hoverPreview(_ item: VaultBrowserItem) -> some View {
        // 호버 미리보기 크기는 200~1000px 범위입니다. (PRD 5.2)
        let previewSize = viewModel.hoverPreviewSize
        return VStack(spacing: 12) {
            if item.hasThumbnail {
                BrowserThumbnailView(
                    viewModel: viewModel,
                    item: item,
                    size: previewSize - 32,
                    renditionPixelSize: 1_024
                )
            } else if item.isDirectory {
                folderTileOrIcon(item, cellSize: previewSize - 32)
            } else {
                BrowserItemIcon(kind: item.kind, size: 96)
            }
            Text(item.name)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(item.detailText)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let record = viewModel.recentDownload(for: item) {
                Label(
                    "최근 다운로드: \(record.locationDisplay)",
                    systemImage: "arrow.down.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(width: previewSize)
        .accessibilityLabel("\(item.name) 미리보기")
    }

    /// 누른 항목이 선택에 들어 있으면 모든 동작이 선택 전체에 적용됩니다.
    /// 한 항목에만 쓸 수 있는 동작은 그때 숨깁니다.
    @ViewBuilder
    func itemMenu(_ item: VaultBrowserItem) -> some View {
        let count = viewModel.menuTargetCount(for: item)
        Button {
            viewModel.toggleFavorites(for: item)
        } label: {
            Label(
                menuTitle(viewModel.isFavorite(item) ? "즐겨찾기 해제" : "즐겨찾기에 추가", count: count),
                systemImage: "star"
            )
        }
        if item.isDirectory, count == 1 {
            folderQualityPolicyMenu(item)
        }
        if !viewModel.favorites.folders.isEmpty {
            Menu {
                ForEach(viewModel.favorites.folderOptions()) { option in
                    Button(viewModel.favorites.trailText(ofFolder: option.id)) {
                        viewModel.addFavorites(viewModel.menuTargets(for: item), toFolder: option.id)
                    }
                }
            } label: {
                Label(menuTitle("즐겨찾기 폴더에 넣기", count: count), systemImage: "star.square.on.square")
            }
        }
        if count == 1 {
            Button {
                renameTarget = item
                renameText = item.name
            } label: {
                Label("이름 바꾸기", systemImage: "pencil")
            }
        }
        Button {
            destinationRequest = MoveDestinationRequest(
                operation: .move,
                items: viewModel.menuTargets(for: item)
            )
        } label: {
            Label(menuTitle("이동…", count: count), systemImage: "arrow.right.doc.on.clipboard")
        }
        Button {
            destinationRequest = MoveDestinationRequest(
                operation: .copy,
                items: viewModel.menuTargets(for: item)
            )
        } label: {
            Label(menuTitle("복사…", count: count), systemImage: "doc.on.doc")
        }
        Button {
            inspectorRequest = BrowserInspectorRequest(items: viewModel.menuTargets(for: item))
        } label: {
            Label(menuTitle("속성", count: count), systemImage: "info.circle")
        }
        if viewModel.canDownload {
            Button {
                Task { await viewModel.download(items: viewModel.menuTargets(for: item)) }
            } label: {
                Label(menuTitle("내려받기", count: count), systemImage: "arrow.down.circle")
            }
        }
        if count == 1 {
            singleItemMenu(item)
        }
        Button {
            viewModel.hide(viewModel.menuTargets(for: item))
        } label: {
            Label(menuTitle("숨기기", count: count), systemImage: "eye.slash")
        }
        Button {
            viewModel.toggleSelection(item)
        } label: {
            Label(
                viewModel.selection.isSelectionMode && viewModel.selection.isSelected(item.id) ? "선택 해제" : "선택",
                systemImage: "checkmark.circle"
            )
        }
        Button(role: .destructive) {
            viewModel.askToDelete(items: viewModel.menuTargets(for: item))
        } label: {
            Label(menuTitle("삭제", count: count), systemImage: "trash")
        }
    }

    @ViewBuilder
    private func singleItemMenu(_ item: VaultBrowserItem) -> some View {
        if let integrity = viewModel.integrity {
            Button {
                integrity.select(item)
                showsIntegrity = true
            } label: {
                Label("무결성 검사…", systemImage: "checkmark.shield")
            }
        }
        if item.kind == .archive, viewModel.actions.archiveExtract != nil {
            Button {
                archiveTarget = item
            } label: {
                Label("압축 풀기", systemImage: "archivebox")
            }
        }
        if let record = viewModel.recentDownload(for: item), record.canOpen {
            Button {
                Task { await viewModel.openRecentDownload(for: item) }
            } label: {
                Label("최근 다운로드 위치 열기", systemImage: "arrow.down.circle")
            }
        }
    }

    /// 폴더의 기본 동영상 화질 정책을 고릅니다. 정하지 않은 폴더는 상위 폴더 정책을 따릅니다.
    func folderQualityPolicyMenu(_ item: VaultBrowserItem) -> some View {
        Menu {
            Picker("동영상 화질 정책", selection: folderQualityPolicyBinding(for: item)) {
                Text(FolderQualityPolicy.defaultMenuTitle).tag(FolderQualityPolicy?.none)
                ForEach(FolderQualityPolicy.allCases, id: \.self) { policy in
                    Text(policy.koreanTitle).tag(Optional(policy))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("동영상 화질 정책", systemImage: "tv")
        }
    }

    func folderQualityPolicyBinding(for item: VaultBrowserItem) -> Binding<FolderQualityPolicy?> {
        Binding(
            get: { mediaViewModel.folderQualityPolicy(forFolderAt: item.path) },
            set: { mediaViewModel.setFolderQualityPolicy($0, forFolderAt: item.path) }
        )
    }

    /// 화면에 보이는 순서 그대로입니다. 뷰어와 음악의 다음 항목이 목록과 같아야 합니다.
    private var displayedItems: [VaultBrowserItem] {
        filteredGroups.flatMap(\.items)
    }

    func handleTap(_ item: VaultBrowserItem) {
        if viewModel.selection.isSelectionMode {
            viewModel.toggleSelection(item)
        } else if item.isDirectory {
            viewModel.open(item)
        } else if item.playsInMusicPlayer {
            mediaViewModel.music.play(item, in: displayedItems)
            onOpenMusic()
        } else {
            // 파일은 인앱 미디어 뷰어로 엽니다. 내용은 루트가 넘긴 뷰 모델의
            // MediaActions(앱에서는 실제 보관함 연동)로 불러옵니다.
            mediaViewModel.open(item: item, in: displayedItems.filter { !$0.playsInMusicPlayer })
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
        // 드롭 이동도 충돌 시 자동 덮어쓰지 않고 다이얼로그를 거칩니다.
        viewModel.requestMoveOrCopy(items: moving, to: target.path, operation: .move)
        return true
    }

    // MARK: - 툴바와 토스트

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        if viewModel.selection.isSelectionMode {
            selectionToolbarContent
        } else {
            browsingToolbarContent
        }
    }

    /// 선택 모드 툴바입니다. 아이폰 폭에서 버튼이 밀려 사라지지 않도록
    /// 선택에 필요한 것만 둡니다(이슈 #16).
    @ToolbarContentBuilder
    var selectionToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("완료") {
                viewModel.endSelection()
            }
            .accessibilityLabel("선택 모드 끝내기")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("전체 선택") {
                viewModel.selectAllCurrent(displayedItems)
            }
            .keyboardShortcut("a", modifiers: .command)
            Button("전체 해제") {
                viewModel.deselectAll()
            }
            .disabled(viewModel.selection.isEmpty)
            Menu {
                Text("옆으로 끌면 범위 선택, 위아래로 밀면 스크롤돼요.")
                if viewModel.canDownload {
                    Button {
                        Task { await viewModel.download(items: viewModel.selectedItems) }
                    } label: {
                        Label("내려받기", systemImage: "arrow.down.circle")
                    }
                }
                Button {
                    destinationRequest = MoveDestinationRequest(
                        operation: .move,
                        items: viewModel.selectedItems
                    )
                } label: {
                    Label("이동…", systemImage: "arrow.right.doc.on.clipboard")
                }
                Button {
                    destinationRequest = MoveDestinationRequest(
                        operation: .copy,
                        items: viewModel.selectedItems
                    )
                } label: {
                    Label("복사…", systemImage: "doc.on.doc")
                }
                Button {
                    inspectorRequest = BrowserInspectorRequest(items: viewModel.selectedItems)
                } label: {
                    Label("속성", systemImage: "info.circle")
                }
                Button {
                    viewModel.hide(viewModel.selectedItems)
                } label: {
                    Label("숨기기", systemImage: "eye.slash")
                }
                Button(role: .destructive) {
                    viewModel.askToDelete(items: viewModel.selectedItems)
                } label: {
                    Label("삭제", systemImage: "trash")
                }
            } label: {
                Label(
                    "\(viewModel.selection.count)개 선택됨",
                    systemImage: "checkmark.circle"
                )
            }
            .disabled(viewModel.selection.isEmpty)
            .accessibilityLabel("선택한 항목 작업")
        }
    }

    @ToolbarContentBuilder
    var browsingToolbarContent: some ToolbarContent {
        if viewModel.history.canGoUp {
            ToolbarItem(placement: .topBarLeading) { backMenu }
            ToolbarItem(placement: .topBarLeading) {
                Button("보관함 홈", systemImage: "house") { viewModel.goHome() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                    .accessibilityHint("맨 위 폴더로 돌아가요")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if viewModel.history.canGoUp {
                Button("선택") {
                    viewModel.selection.isSelectionMode = true
                }
            }
            Menu {
                if viewModel.canUpload {
                    BrowserUploadButtons(viewModel: viewModel)
                }
                Button {
                    showsCreateFolder = true
                } label: {
                    Label("새 폴더", systemImage: "folder.badge.plus")
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            } label: {
                Label("추가", systemImage: "plus")
            }

            BrowserViewOptionsMenu(
                preferences: $viewModel.preferences,
                hoverPreviewSize: horizontalSizeClass == .regular ? $viewModel.hoverPreviewSize : nil
            ) {
                Button("선택", systemImage: "checkmark.circle") {
                    viewModel.selection.isSelectionMode = true
                }
                Button("검색", systemImage: "magnifyingglass", action: onSearch)
                    .keyboardShortcut("f", modifiers: .command)
                Button("속성", systemImage: "info.circle") {
                    inspectorRequest = BrowserInspectorRequest(items: viewModel.selectedItems)
                }
                .keyboardShortcut("i", modifiers: .command)
            }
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

    func itemTitleBlock(_ item: VaultBrowserItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.name)
                .lineLimit(1)
            Group {
                if item.isDirectory {
                    BrowserFolderDetail(viewModel: viewModel, folder: item)
                } else {
                    Text(item.detailText)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

// swiftlint:enable function_body_length
