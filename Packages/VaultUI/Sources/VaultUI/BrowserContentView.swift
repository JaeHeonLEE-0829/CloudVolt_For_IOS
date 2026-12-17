// swiftlint:disable type_body_length function_body_length
import SwiftUI
import VaultCore

/// 드래그 선택용 항목 위치 상자입니다. 값이 바뀌어도 화면을 다시 그리지 않습니다.
@MainActor
final class BrowserItemFrameBox {
    var frames: [String: CGRect] = [:]
}

/// 드래그 선택용 항목 프레임 수집 키입니다.
struct BrowserItemFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 현재 폴더 내용입니다. 목록/아이콘, 분류 헤더, 다중 선택, Undo 토스트를 담습니다.
struct BrowserContentView: View {
    @Bindable var viewModel: BrowserViewModel
    @Bindable var searchViewModel: SearchViewModel
    /// 인앱 미디어 뷰어 뷰 모델입니다. 루트가 실연동 액션으로 만들어 넘깁니다.
    @Bindable var mediaViewModel: MediaViewModel
    @Binding var showsInspector: Bool
    var onJump: (SearchJumpTarget) -> Void
    var onOpenMusic: () -> Void

    @State var searchText = ""
    @State var newFolderName = ""
    @State var showsCreateFolder = false
    @State var renameTarget: VaultBrowserItem?
    @State var renameText = ""
    @State var hoveredItem: VaultBrowserItem?
    @State var showsSearch = false
    @State var showsIntegrity = false
    @State var showsMediaViewer = false
    @State var destinationRequest: MoveDestinationRequest?
    /// 압축 풀기 시트를 연 압축 파일입니다.
    @State var archiveTarget: VaultBrowserItem?
    /// 화면에 보이는 항목 위치입니다. 스크롤마다 바뀌므로 화면을 다시
    /// 그리지 않도록 참조 상자에 담습니다(이슈 #12).
    @State var itemFrames = BrowserItemFrameBox()
    /// 드래그 범위 선택의 시작점과 현재점입니다(화면 전체 좌표).
    @State var dragStart: CGPoint?
    @State var dragCurrent: CGPoint?
    /// 세로로 시작해 스크롤에 맡긴 드래그의 시작점입니다.
    @State var scrollDragStart: CGPoint?
    /// 손을 떼거나 시스템이 끊어도 저절로 `false`가 됩니다.
    @GestureState var isDragging = false
    @State var hoverTask: Task<Void, Never>?
    @Namespace var viewerTransition
    /// 뒤로 쓰는 동안 목록이 손가락을 따라 움직인 거리입니다.
    @State var backSwipeOffset: CGFloat = 0

    @Environment(\.horizontalSizeClass) var horizontalSizeClass

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.showsSampleDataBanner {
                SampleDataBannerView()
            }
            breadcrumbBar
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .offset(x: backSwipeOffset)
                .gesture(backSwipeGesture)
                // 마지막 줄이 재생 막대에 가리지 않게 합니다.
                .contentMargins(.bottom, mediaViewModel.music.currentItem == nil ? 0 : 72, for: .scrollContent)
                .sheet(item: $archiveTarget, onDismiss: refreshAfterExtract) { item in
                    if let actions = viewModel.actions.archiveExtract {
                        ArchiveExtractView(item: item, actions: actions)
                    }
                }
        }
        .navigationTitle(VaultPath.lastComponent(of: viewModel.currentPath))
        .task {
            if !viewModel.hasLoadedLiveItems {
                await viewModel.refreshItems()
            }
        }
        .task(id: viewModel.currentPath) {
            viewModel.cancelThumbnailPrefetches()
            viewModel.loadCurrentFolderIfNeeded()
        }
        .searchable(text: $searchText, prompt: "현재 폴더에서 찾기")
        .toolbar { toolbarContent }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if viewModel.isPreparingDownload {
                    ProgressView("내려받을 파일을 확인하는 중이에요…")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                }
                if viewModel.isPreparingUpload {
                    ProgressView("올릴 항목을 준비하는 중이에요…")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                }
                if let job = viewModel.moveJob {
                    MoveJobBannerView(viewModel: viewModel, job: job)
                }
                undoToast
            }
        }
        .sheet(item: $destinationRequest) { request in
            MoveDestinationPickerView(viewModel: viewModel, request: request)
        }
        .sheet(item: pendingConflictBinding) { conflict in
            MoveConflictDialogView(viewModel: viewModel, conflict: conflict)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: compactInspectorPresented) {
            NavigationStack {
                BrowserInspectorView(viewModel: viewModel)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("닫기") { showsInspector = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: mediaViewModel.isPlaying) { _, isPlaying in
            if isPlaying {
                mediaViewModel.music.pause()
            }
        }
        .fullScreenCover(isPresented: $showsMediaViewer, onDismiss: { mediaViewModel.close() }, content: {
            NavigationStack {
                MediaViewerView(viewModel: mediaViewModel) {
                    showsMediaViewer = false
                }
            }
            // 누른 썸네일에서 커지며 열리고, 아래로 쓸어내리면 그 자리로 닫힙니다.
            .navigationTransition(.zoom(sourceID: mediaViewModel.currentItem?.id ?? "", in: viewerTransition))
        })
        .sheet(isPresented: $showsSearch) {
            NavigationStack {
                VaultSearchView(viewModel: searchViewModel, onJump: onJump)
            }
        }
        .sheet(isPresented: $showsIntegrity) {
            integritySheet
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
        .confirmationDialog(
            deleteConfirmationTitle,
            isPresented: deleteConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("삭제", role: .destructive) {
                viewModel.confirmPendingDelete()
            }
            Button("취소", role: .cancel) {
                viewModel.cancelPendingDelete()
            }
        } message: {
            Text("휴지통으로 옮겨요. 잠시 동안은 실행 취소할 수 있어요.")
        }
        .alert("문제가 생겼어요", isPresented: errorPresented) {
            Button("확인") { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("내려받기를 시작했어요", isPresented: downloadNoticePresented) {
            Button("확인") { viewModel.dismissDownloadNotice() }
        } message: {
            Text(viewModel.downloadNotice ?? "")
        }
    }

    @ViewBuilder
    var integritySheet: some View {
        if let integrity = viewModel.integrity {
            NavigationStack {
                IntegrityVerifyView(viewModel: integrity, browserViewModel: viewModel)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("닫기") { showsIntegrity = false }
                        }
                    }
            }
        }
    }

    /// 압축을 풀며 만든 새 폴더가 바로 보이게 합니다.
    func refreshAfterExtract() {
        Task { await viewModel.refreshCurrentFolder() }
    }

    var downloadNoticePresented: Binding<Bool> {
        Binding(
            get: { viewModel.downloadNotice != nil },
            set: { if !$0 { viewModel.dismissDownloadNotice() } }
        )
    }

    var renamePresented: Binding<Bool> {
        Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )
    }

    var pendingConflictBinding: Binding<PendingMoveConflict?> {
        Binding(
            get: { viewModel.pendingMoveConflict },
            set: { if $0 == nil { viewModel.cancelPendingMoveConflict() } }
        )
    }

    /// iPhone(compact)에서는 인스펙터 대신 속성 시트로 보여줍니다.
    var compactInspectorPresented: Binding<Bool> {
        Binding(
            get: { showsInspector && horizontalSizeClass == .compact },
            set: { showsInspector = $0 }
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

    /// 보여 줄 항목이 없을 때의 화면입니다(불러오는 중·실패·빈 폴더).
    @ViewBuilder
    var emptyContent: some View {
        switch viewModel.emptyFolderState {
        case .loading:
            VStack(spacing: 14) {
                ProgressView()
                Text(viewModel.loadingFolderMessage)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label("불러오지 못했어요", systemImage: "exclamationmark.triangle")
            } description: {
                Text("이 폴더를 불러오지 못했어요. 연결을 확인하고 다시 시도해 주세요.")
            } actions: {
                Button("다시 시도") {
                    Task { await viewModel.refreshCurrentFolder() }
                }
            }
        case .empty:
            ContentUnavailableView {
                Label("빈 폴더", systemImage: "folder")
            } description: {
                Text("이 폴더에는 아직 항목이 없어요.")
            } actions: {
                if !viewModel.showsSampleDataBanner {
                    Button("다시 불러오기") {
                        Task { await viewModel.refreshCurrentFolder() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    var content: some View {
        if filteredGroups.allSatisfy(\.items.isEmpty) {
            emptyContent
        } else {
            // 선택 모드에서 옆으로 끌면 드래그 사각형으로 범위를 고르고,
            // 위아래로 밀면 그대로 스크롤합니다.
            ScrollViewReader { proxy in
                ZStack(alignment: .topLeading) {
                    if viewModel.preferences.viewMode == .list {
                        listContent
                    } else {
                        gridContent
                    }
                    dragSelectionOverlay
                }
                .task {
                    if let anchor = viewModel.scrollAnchorItemID {
                        proxy.scrollTo(anchor, anchor: .center)
                        // 아직 그리지 않은 줄의 높이는 어림값이라, 실제 높이가 정해지면 한 번 더 맞춥니다.
                        try? await Task.sleep(for: .milliseconds(100))
                        proxy.scrollTo(anchor, anchor: .center)
                    }
                }
                // 폴더를 옮기면 맨 위나 돌아온 항목부터 보여 줍니다. 이전 폴더의 위치가 남으면
                // 다른 항목을 누르기 쉽습니다.
                .id(viewModel.currentPath)
            }
            .onPreferenceChange(BrowserItemFramePreferenceKey.self) { frames in
                itemFrames.frames = frames
            }
            // 평소에도 켜 두면 빠르게 쓸 때 뒤로 쓸기를 가로챕니다.
            .simultaneousGesture(dragSelectionGesture, isEnabled: viewModel.selection.isSelectionMode)
            .onChange(of: isDragging) { _, dragging in
                if !dragging {
                    dragStart = nil
                    dragCurrent = nil
                    scrollDragStart = nil
                    viewModel.endDragSelection()
                }
            }
        }
    }

    @ViewBuilder
    var dragSelectionOverlay: some View {
        if let dragStart, let dragCurrent {
            let rect = CGRect(
                x: min(dragStart.x, dragCurrent.x),
                y: min(dragStart.y, dragCurrent.y),
                width: abs(dragCurrent.x - dragStart.x),
                height: abs(dragCurrent.y - dragStart.y)
            )
            GeometryReader { proxy in
                let origin = proxy.frame(in: .global).origin
                RoundedRectangle(cornerRadius: 4)
                    .fill(CloudVaultDesignTokens.primaryAccent.opacity(0.15))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(CloudVaultDesignTokens.primaryAccent, lineWidth: 1)
                    }
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX - origin.x, y: rect.minY - origin.y)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    var dragSelectionGesture: some Gesture {
        // 이슈 #24: List 행 안에서는 이름 붙인 좌표 공간을 찾지 못해 화면 전체
        // 좌표가 나옵니다. 손가락과 행 위치를 모두 화면 전체 좌표로 맞춥니다.
        DragGesture(
            minimumDistance: 12,
            coordinateSpace: .global
        )
        .updating($isDragging) { _, state, _ in
            state = true
        }
        .onChanged { value in
            guard viewModel.selection.isSelectionMode else {
                return
            }
            if dragStart != value.startLocation {
                guard scrollDragStart != value.startLocation else {
                    return
                }
                guard abs(value.translation.width) > abs(value.translation.height) else {
                    scrollDragStart = value.startLocation
                    return
                }
                dragStart = value.startLocation
                viewModel.beginDragSelection()
            }
            dragCurrent = value.location
            let frames = itemFrames.frames.map { id, rect in
                BrowserItemFrame(
                    itemID: id,
                    rect: BrowserSelectionRect(
                        x: rect.minX,
                        y: rect.minY,
                        width: rect.width,
                        height: rect.height
                    )
                )
            }
            viewModel.updateDragSelection(
                frames: frames,
                dragRect: BrowserSelectionRect(
                    from: value.startLocation.x,
                    value.startLocation.y,
                    to: value.location.x,
                    value.location.y
                )
            )
        }
    }

    /// 삭제 확인 창 제목입니다(이슈 #24).
    var deleteConfirmationTitle: String {
        let count = viewModel.deleteConfirmationItems.count
        if count == 1, let item = viewModel.deleteConfirmationItems.first {
            return "\(item.name)을(를) 삭제할까요?"
        }
        return "\(count)개 항목을 삭제할까요?"
    }

    var deleteConfirmationPresented: Binding<Bool> {
        Binding(
            get: { !viewModel.deleteConfirmationItems.isEmpty },
            set: { isPresented in
                if !isPresented {
                    viewModel.cancelPendingDelete()
                }
            }
        )
    }

    /// 항목 프레임을 화면 전체 좌표로 보고합니다. 선택 모드에서만 씁니다.
    @ViewBuilder
    func frameReporter(for item: VaultBrowserItem) -> some View {
        if viewModel.selection.isSelectionMode {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: BrowserItemFramePreferenceKey.self,
                    value: [item.id: proxy.frame(in: .global)]
                )
            }
        }
    }

    var listContent: some View {
        List {
            ForEach(filteredGroups) { group in
                Section {
                    if !group.isCollapsed {
                        ForEach(group.items) { item in
                            itemRow(item)
                                .onAppear { viewModel.prefetchThumbnails(after: item, in: group.items) }
                        }
                    }
                } header: {
                    groupHeader(group)
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await viewModel.refreshCurrentFolder() }
        .scrollDisabled(dragStart != nil)
    }

    var gridContent: some View {
        let cellSize = viewModel.preferences.viewMode.iconCellSize ?? 96
        return ScrollView {
            // 그룹마다 격자를 따로 두면 화면 밖 그룹의 항목으로는 스크롤하지 못합니다.
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: cellSize), spacing: 16)],
                spacing: 16
            ) {
                ForEach(filteredGroups) { group in
                    Section {
                        if !group.isCollapsed {
                            ForEach(group.items) { item in
                                itemCell(item, cellSize: cellSize)
                                    .onAppear { viewModel.prefetchThumbnails(after: item, in: group.items) }
                            }
                        }
                    } header: {
                        groupHeader(group)
                    }
                }
            }
            .padding()
        }
        .refreshable { await viewModel.refreshCurrentFolder() }
        .scrollDisabled(dragStart != nil)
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
            rowLeadingIcon(item)
            itemTitleBlock(item)
            Spacer()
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
        }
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
        .accessibilityHint(item.isDirectory ? "두 번 탭하면 폴더가 열려요" : "두 번 탭하면 선택돼요")
        .accessibilityAddTraits(viewModel.selection.isSelected(item.id) ? .isSelected : [])
    }
}

// swiftlint:enable type_body_length function_body_length
