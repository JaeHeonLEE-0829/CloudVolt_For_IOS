// swiftlint:disable function_body_length opening_brace
import SwiftUI
import VaultCore
#if canImport(UIKit)
    import UIKit
#endif

/// 썸네일 데이터를 이미지로 보여줍니다. 데이터가 없으면 종류
/// 아이콘으로 폴백합니다. 폴더 타일과 호버 미리보기가 공유합니다.
struct BrowserThumbnailView: View {
    @Bindable var viewModel: BrowserViewModel
    let item: VaultBrowserItem
    let size: Double
    var renditionPixelSize: Int = 256

    #if canImport(UIKit)
        /// 화면을 다시 그릴 때마다 풀지 않도록, 압축을 푼 이미지를 들고 있습니다.
        @State private var image: UIImage?
    #endif

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            content
            if item.kind == .video {
                Image(systemName: "play.circle.fill")
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(2)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: item.id) {
            #if canImport(UIKit)
                let data = await viewModel.thumbnailData(
                    for: item,
                    renditionPixelSize: renditionPixelSize
                )
                guard !Task.isCancelled else {
                    return
                }
                image = await data.flatMap(UIImage.init(data:))?.byPreparingForDisplay()
            #endif
        }
    }

    @ViewBuilder
    private var content: some View {
        #if canImport(UIKit)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                placeholder
            }
        #else
            placeholder
        #endif
    }

    private var placeholder: some View {
        Image(systemName: item.kind.systemImage)
            .font(.system(size: size * 0.45))
            .foregroundStyle(item.kind.tintColor)
            .frame(width: size, height: size)
            .background(item.kind.tintColor.opacity(0.15))
    }
}

/// 아이콘 셀·메뉴·툴바·토스트입니다.
extension BrowserContentView {
    func itemCell(_ item: VaultBrowserItem, cellSize: Double) -> some View {
        VStack(spacing: 8) {
            folderTileOrIcon(item, cellSize: cellSize)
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
            Text(item.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            HStack(spacing: 4) {
                if viewModel.recentDownload(for: item) != nil {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("최근 다운로드 위치 있음")
                }
            }
            .font(.caption)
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
        let previews = viewModel.folderPreviewItems(for: item)
        if item.isDirectory, !previews.isEmpty {
            // 폴더 타일 2×2 미리보기입니다. 내부 첫 4개 사진/동영상
            // 썸네일을 보여주고, 모자란 칸은 빈 칸으로 채웁니다.
            // 썸네일 데이터가 없으면 종류 아이콘으로 폴백합니다.
            let slotSize = cellSize / 2 - 4
            LazyVGrid(
                columns: [GridItem(.fixed(slotSize)), GridItem(.fixed(slotSize))],
                spacing: 4
            ) {
                ForEach(0 ..< 4, id: \.self) { index in
                    if index < previews.count {
                        BrowserThumbnailView(
                            viewModel: viewModel,
                            item: previews[index],
                            size: slotSize
                        )
                        .accessibilityHidden(true)
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.secondary.opacity(0.08))
                            .frame(width: slotSize, height: slotSize)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityLabel("\(item.name) 폴더, 미리보기 \(previews.count)개")
        } else if item.kind == .image || item.kind == .video {
            BrowserThumbnailView(
                viewModel: viewModel,
                item: item,
                size: cellSize * 0.72
            )
            .accessibilityHidden(true)
        } else {
            itemIcon(item, size: cellSize * 0.55)
        }
    }

    /// 목록 보기 줄 맨 앞 그림입니다. 사진·동영상은 썸네일을 보여 주고,
    /// 나머지와 썸네일을 못 만든 항목은 종류 아이콘으로 둡니다.
    ///
    /// 아이콘 보기와 같은 픽셀 크기(256)를 써서 한 번 만든 썸네일을
    /// 두 보기가 함께 씁니다.
    @ViewBuilder
    func rowLeadingIcon(_ item: VaultBrowserItem) -> some View {
        if !item.isDirectory, item.kind == .image || item.kind == .video {
            BrowserThumbnailView(viewModel: viewModel, item: item, size: 32)
                .accessibilityHidden(true)
        } else {
            itemIcon(item, size: 32)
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
            if item.kind == .image || item.kind == .video {
                BrowserThumbnailView(
                    viewModel: viewModel,
                    item: item,
                    size: previewSize - 32,
                    renditionPixelSize: 1_024
                )
            } else if item.isDirectory, !viewModel.folderPreviewItems(for: item).isEmpty {
                folderTileOrIcon(item, cellSize: previewSize - 32)
            } else {
                itemIcon(item, size: 96)
            }
            Text(item.name)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(detailText(item))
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
            destinationRequest = MoveDestinationRequest(
                operation: .move,
                items: menuTargets(for: item)
            )
        } label: {
            Label("이동…", systemImage: "arrow.right.doc.on.clipboard")
        }
        Button {
            destinationRequest = MoveDestinationRequest(
                operation: .copy,
                items: menuTargets(for: item)
            )
        } label: {
            Label("복사…", systemImage: "doc.on.doc")
        }
        Button {
            if !viewModel.selection.isSelected(item.id) {
                viewModel.toggleSelection(item)
            }
            showsInspector = true
        } label: {
            Label("속성", systemImage: "info.circle")
        }
        if let record = viewModel.recentDownload(for: item), record.canOpen {
            Button {
                Task { await viewModel.openRecentDownload(for: item) }
            } label: {
                Label("최근 다운로드 위치 열기", systemImage: "arrow.down.circle")
            }
        }
        Button {
            viewModel.toggleSelection(item)
        } label: {
            Label("선택", systemImage: "checkmark.circle")
        }
        Button(role: .destructive) {
            viewModel.askToDelete(items: [item])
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
            // 파일은 인앱 미디어 뷰어로 엽니다. 내용은 루트가 넘긴 뷰 모델의
            // MediaActions(앱에서는 실제 보관함 연동)로 불러옵니다.
            mediaViewModel.open(item: item, in: viewModel.currentItems)
            showsMediaViewer = true
        }
    }

    /// 컨텍스트 메뉴 작업 대상입니다. 선택 모드에서 선택된 항목을
    /// 눌렀으면 선택 전체가 대상이 됩니다.
    func menuTargets(for item: VaultBrowserItem) -> [VaultBrowserItem] {
        if viewModel.selection.isSelectionMode,
           viewModel.selection.isSelected(item.id),
           viewModel.selectedItems.count > 1
        {
            return viewModel.selectedItems
        }
        return [item]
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
                viewModel.selectAllCurrent()
            }
            .keyboardShortcut("a", modifiers: .command)
            Button("전체 해제") {
                viewModel.deselectAll()
            }
            .disabled(viewModel.selection.isEmpty)
            Menu {
                Text("옆으로 끌면 범위 선택, 위아래로 밀면 스크롤돼요.")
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
                    showsInspector = true
                } label: {
                    Label("속성", systemImage: "info.circle")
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
                Section("호버 미리보기 크기") {
                    Slider(
                        value: $viewModel.hoverPreviewSize,
                        in: 200 ... 1_000,
                        step: 50
                    ) {
                        Text("호버 미리보기 크기")
                    } minimumValueLabel: {
                        Text("200")
                    } maximumValueLabel: {
                        Text("1000")
                    }
                    Text("\(Int(viewModel.hoverPreviewSize))px")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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

            Button("선택") {
                viewModel.selection.isSelectionMode = true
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

// swiftlint:enable function_body_length opening_brace
