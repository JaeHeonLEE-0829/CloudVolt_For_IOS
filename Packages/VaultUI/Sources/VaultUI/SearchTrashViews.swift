import SwiftUI
import VaultCore

// swiftlint:disable type_body_length
/// 보관함 전체 검색 화면입니다. 범위 칩, 최근 검색어, 결과, 폴더 점프를 담습니다.
/// 결과는 보관함처럼 목록·아이콘 보기와 정렬·분류를 고를 수 있습니다.
struct VaultSearchView: View {
    @Bindable var viewModel: SearchViewModel
    /// 썸네일과 검색 결과 보기 설정을 씁니다.
    @Bindable var browserViewModel: BrowserViewModel
    var onJump: (SearchJumpTarget) -> Void

    @State private var gridWidth: CGFloat = 0
    @Environment(\.dismiss) private var dismiss

    private var preferences: BrowserDisplayPreferences {
        browserViewModel.searchPreferences
    }

    /// 숨긴 항목은 검색에도 나오지 않습니다.
    private var results: [VaultSearchResult] {
        viewModel.results.filter { !browserViewModel.isHidden($0.item) }
    }

    /// 결과가 화면에 나오는 때입니다. 이때만 아이콘 보기로 바꿉니다.
    private var showsResults: Bool {
        !viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty
            && !viewModel.isSearching && !results.isEmpty
    }

    var body: some View {
        let groups = BrowserSorter.grouped(results.map(\.item), preferences: preferences)
        Group {
            if showsResults, let minimumCellSize = preferences.viewMode.iconCellSize {
                resultGrid(groups: groups, minimumCellSize: minimumCellSize)
            } else {
                VaultList {
                    if viewModel.showsSampleDataBanner {
                        Section {
                            SampleDataBannerView()
                                .listRowInsets(EdgeInsets())
                        }
                    }
                    indexStatusSection
                    scopeSection
                    if viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        recentSection
                    } else {
                        resultsSection(groups: groups)
                    }
                }
            }
        }
        // minWidth가 없으면 넓어진 격자가 이 틀까지 넓혀, 회전한 뒤 폭을 다시 못 줄입니다.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .vaultBackground()
        .navigationTitle("검색")
        .toolbar { viewOptionsToolbar }
        .searchable(
            text: $viewModel.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "파일 또는 폴더 이름 검색"
        )
        .onSubmit(of: .search) {
            Task { await viewModel.search() }
        }
        .task {
            await viewModel.load()
            await browserViewModel.refreshHiddenItems()
        }
        .task(id: viewModel.query) { await viewModel.searchAsTyped() }
        .alert("문제가 생겼어요", isPresented: errorPresented) {
            Button("확인") { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )
    }

    private var viewOptionsToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            BrowserViewOptionsMenu(preferences: $browserViewModel.searchPreferences) {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var indexStatusSection: some View {
        if viewModel.indexStatus != .ready {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.indexStatus.koreanTitle)
                            .font(.headline)
                        Text(
                            viewModel.indexStatus == .failed
                                ? "보관함의 이름을 다 모으지 못해 일부만 검색돼요. 연결을 확인하고 다시 시도해 주세요."
                                : "처음 한 번만 보관함의 이름을 모아요. 그동안에는 지금까지 모은 이름에서 찾아요."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if viewModel.indexStatus == .failed {
                        Button("다시 시도") {
                            Task { await viewModel.rebuildIndex() }
                        }
                        .accessibilityLabel("검색 색인 다시 만들기")
                    } else {
                        ProgressView()
                    }
                }
            }
        }
    }

    private var scopeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.scopeOptions, id: \.koreanTitle) { option in
                    VaultChip(title: option.koreanTitle, isSelected: viewModel.scope == option) {
                        Task { await viewModel.selectScope(option) }
                    }
                }
            }
        }
        .accessibilityLabel("검색 범위")
    }

    private var scopeSection: some View {
        Section {
            scopeChips.plainListRow()
        }
    }

    private var recentSection: some View {
        Section("최근 검색어") {
            if !viewModel.recentSearchEnabled {
                Text("최근 검색어 저장이 꺼져 있어요.")
                    .foregroundStyle(.secondary)
            } else if viewModel.recentQueries.isEmpty {
                Text("아직 최근 검색어가 없어요.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.recentQueries, id: \.self) { recent in
                    Button {
                        Task { await viewModel.useRecentQuery(recent) }
                    } label: {
                        Label(recent, systemImage: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("최근 검색어 \(recent)")
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await viewModel.deleteRecentQuery(recent) }
                        } label: {
                            Label("삭제", systemImage: "trash")
                        }
                    }
                }
                Button("최근 검색어 모두 지우기", role: .destructive) {
                    Task { await viewModel.clearRecentQueries() }
                }
            }
            Toggle(
                "최근 검색어 저장",
                isOn: Binding(
                    get: { viewModel.recentSearchEnabled },
                    set: { enabled in
                        Task { await viewModel.setRecentSearchEnabled(enabled) }
                    }
                )
            )
            .accessibilityHint("끄면 저장된 최근 검색어가 즉시 지워져요")
        }
    }

    private func showInVault(_ item: VaultBrowserItem) {
        Task { await viewModel.recordQuery() }
        viewModel.jump(to: VaultSearchResult(item: item))
        if let target = viewModel.consumeJump() {
            onJump(target)
        }
        dismiss()
    }

    @ViewBuilder
    private func resultsSection(groups: [BrowserItemGroup]) -> some View {
        if viewModel.isSearching || results.isEmpty {
            Section("검색 결과") {
                if viewModel.isSearching {
                    HStack {
                        ProgressView()
                        Text("검색 중이에요…")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ContentUnavailableView {
                        Label("결과 없음", systemImage: "magnifyingglass")
                    } description: {
                        Text("다른 검색어로 다시 시도해 보세요.")
                    }
                }
            }
        } else {
            resultSections(groups: groups) { searchResultRow($0) }
        }
    }

    private func resultGrid(groups: [BrowserItemGroup], minimumCellSize: Double) -> some View {
        let layout = BrowserGridLayout(width: gridWidth, minimumCellSize: minimumCellSize)
        return ScrollView {
            VStack(alignment: .leading, spacing: BrowserGridLayout.margin) {
                if viewModel.showsSampleDataBanner {
                    SampleDataBannerView()
                }
                indexStatusSection
                scopeChips
                LazyVGrid(columns: layout.columns, spacing: BrowserGridLayout.spacing) {
                    resultSections(groups: groups) { searchResultCell($0, cellSize: layout.cellSize) }
                }
            }
            .padding(BrowserGridLayout.margin)
        }
    }

    private func resultSections(
        groups: [BrowserItemGroup],
        @ViewBuilder cell: @escaping (VaultBrowserItem) -> some View
    ) -> some View {
        ForEach(groups) { group in
            Section {
                if !group.isCollapsed {
                    ForEach(group.items) { item in
                        Button {
                            showInVault(item)
                        } label: {
                            cell(item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                showInVault(item)
                            } label: {
                                Label("보관함으로 이동", systemImage: "folder")
                            }
                        }
                        .accessibilityLabel(
                            "\(item.name), \(item.kind.koreanTitle), 위치 \(VaultPath.parent(of: item.path))"
                        )
                        .accessibilityHint("두 번 탭하면 원래 폴더로 이동해요")
                    }
                }
            } header: {
                if group.title.isEmpty {
                    Text(
                        viewModel.results.count >= VaultNameIndex.maximumSearchResults
                            ? "검색 결과 · 앞의 \(results.count.formatted())개만 보여요"
                            : "검색 결과 \(results.count.formatted())개"
                    )
                } else {
                    BrowserGroupHeader(group: group) {
                        browserViewModel.searchPreferences.toggleGroupCollapsed(group.id)
                    }
                }
            }
        }
    }

    /// 사진·동영상은 보관함처럼 썸네일을 보여 줍니다.
    @ViewBuilder
    private func resultPicture(_ item: VaultBrowserItem, size: Double) -> some View {
        if item.isDirectory, size > 44 {
            BrowserFolderTileView(viewModel: browserViewModel, folder: item, cellSize: size)
        } else if item.hasThumbnail {
            BrowserThumbnailView(viewModel: browserViewModel, item: item, size: size)
        } else {
            BrowserItemIcon(kind: item.kind, size: size)
        }
    }

    private func searchResultRow(_ item: VaultBrowserItem) -> some View {
        HStack(spacing: 12) {
            resultPicture(item, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .foregroundStyle(.primary)
                Text(VaultPath.parent(of: item.path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "arrow.turn.up.right")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func searchResultCell(_ item: VaultBrowserItem, cellSize: Double) -> some View {
        VStack(spacing: 4) {
            resultPicture(item, size: cellSize)
                // 그림이 늦게 와도 줄 높이가 바뀌지 않게 합니다.
                .frame(width: cellSize, height: cellSize)
            Text(item.name)
                .font(.footnote)
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.center)
            Text(VaultPath.lastComponent(of: VaultPath.parent(of: item.path)))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: cellSize)
        .contentShape(Rectangle())
    }
}

// swiftlint:enable type_body_length

/// Google Drive 휴지통 화면입니다. 선택 복원/영구 삭제/비우기를 담습니다.
struct VaultTrashView: View {
    @Bindable var viewModel: TrashViewModel

    var body: some View {
        VaultList {
            if viewModel.showsSampleDataBanner {
                Section {
                    SampleDataBannerView()
                        .listRowInsets(EdgeInsets())
                }
            }
            statusSection
            if viewModel.undecryptableCount > 0 {
                Section {
                    Label(
                        "복호화할 수 없는 항목이 \(viewModel.undecryptableCount)개 있어요. "
                            + "다른 비밀번호로 만든 항목일 수 있어요.",
                        systemImage: "lock.trianglebadge.exclamationmark"
                    )
                    .font(.footnote)
                }
            }
            if !viewModel.items.isEmpty {
                Section {
                    ForEach(viewModel.visibleItems) { item in
                        trashRow(item)
                    }
                    if viewModel.hasMoreRows {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            // 줄이 늘 때마다 새로 나타나야 다음 줄도 이어서 넣습니다.
                            .id(viewModel.visibleItems.count)
                            .onAppear { viewModel.showMoreRows() }
                    }
                }
            } else if !viewModel.isLoading, !viewModel.isWorking, !viewModel.isIncomplete {
                ContentUnavailableView {
                    Label("휴지통이 비어 있어요", systemImage: "trash")
                } description: {
                    Text("삭제한 항목이 여기에 표시돼요.")
                }
            }
        }
        .navigationTitle("휴지통")
        .toolbar { trashToolbar }
        .task { await viewModel.load() }
        .onDisappear { viewModel.leave() }
        // 오래 걸릴 수 있어 당긴 표시는 바로 돌려놓고, 진행은 맨 위에 보여 줍니다.
        .refreshable { Task { await viewModel.load() } }
        .alert(
            "선택한 항목을 영구 삭제할까요?",
            isPresented: $viewModel.showsDeleteConfirmation
        ) {
            Button("영구 삭제", role: .destructive) {
                Task { await viewModel.confirmDeleteSelected() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("영구 삭제한 항목은 되돌릴 수 없어요.")
        }
        .alert(
            "휴지통을 비울까요?",
            isPresented: $viewModel.showsEmptyConfirmation
        ) {
            Button("휴지통 비우기", role: .destructive) {
                Task { await viewModel.confirmEmptyTrash() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("휴지통의 모든 항목이 영구 삭제되며 되돌릴 수 없어요.")
        }
        .alert("문제가 생겼어요", isPresented: errorPresented) {
            Button("확인") { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )
    }

    /// 목록이 길어도 보이게 맨 위에 둡니다.
    @ViewBuilder
    private var statusSection: some View {
        if viewModel.isWorking {
            progressSection(workingText)
        } else if viewModel.isLoading {
            progressSection(
                viewModel.readCount > 0
                    ? "휴지통을 불러오는 중이에요… \(viewModel.readCount.formatted())개 확인했어요"
                    : "휴지통을 불러오는 중이에요…"
            )
        } else if viewModel.isIncomplete {
            Section {
                HStack {
                    Label("일부를 불러오지 못했어요", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                    Spacer()
                    Button("다시 시도") {
                        Task { await viewModel.load() }
                    }
                    .accessibilityLabel("휴지통 다시 불러오기")
                }
            }
        }
        if !viewModel.isWorking, let notice = viewModel.noticeMessage {
            Section {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var workingText: String {
        switch viewModel.emptyProgress {
        case nil:
            "휴지통 항목을 처리하는 중이에요…"
        case let .reading(count):
            "비울 항목을 확인하는 중이에요… \(count.formatted())개"
        case let .deleting(done, total):
            "휴지통을 비우는 중이에요… \(total.formatted())개 중 \(done.formatted())개"
        }
    }

    private func progressSection(_ text: String) -> some View {
        Section {
            HStack {
                ProgressView()
                Text(text)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ToolbarContentBuilder
    private var trashToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("복원 충돌", selection: $viewModel.restorePolicy) {
                    ForEach(TrashRestorePolicy.allCases, id: \.self) { policy in
                        Text(policy.koreanTitle).tag(policy)
                    }
                }
            } label: {
                Label("복원 옵션", systemImage: "arrow.uturn.backward.circle")
            }
            Button {
                Task { await viewModel.restoreSelected() }
            } label: {
                Label("선택 복원", systemImage: "arrow.uturn.backward")
            }
            .disabled(!viewModel.hasSelection || viewModel.isWorking)
            .accessibilityLabel("선택한 항목 복원")
            Button(role: .destructive) {
                viewModel.requestDeleteSelected()
            } label: {
                Label("선택 삭제", systemImage: "trash")
            }
            .disabled(!viewModel.hasSelection || viewModel.isWorking)
            .accessibilityLabel("선택한 항목 영구 삭제")
            Button(role: .destructive) {
                viewModel.requestEmptyTrash()
            } label: {
                Label("휴지통 비우기", systemImage: "trash.slash")
            }
            .disabled(viewModel.items.isEmpty || viewModel.isWorking)
            .accessibilityLabel("휴지통 비우기")
        }
    }

    private func trashRow(_ item: VaultTrashItem) -> some View {
        HStack(spacing: 12) {
            Image(
                systemName: viewModel.selectedIDs.contains(item.id)
                    ? "checkmark.circle.fill" : "circle"
            )
            .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
            .accessibilityHidden(true)
            BrowserItemIcon(kind: item.kind, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.displayName)
                    if let marker = viewModel.marker(for: item) {
                        Text(marker.kind.koreanTitle)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                }
                Text(trashSubtitle(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !item.isDirectory {
                Text(
                    ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { viewModel.toggleSelection(item) }
        .accessibilityLabel(trashAccessibilityLabel(item))
        .accessibilityHint("두 번 탭하면 선택하거나 선택을 해제해요")
        .accessibilityAddTraits(
            viewModel.selectedIDs.contains(item.id) ? [.isSelected] : []
        )
    }

    private func trashSubtitle(_ item: VaultTrashItem) -> String {
        var parts: [String] = []
        if let originalPath = item.originalPath {
            parts.append(originalPath)
        } else {
            parts.append("원래 위치 알 수 없음")
        }
        if let trashedAt = item.trashedAt {
            parts.append(
                "삭제 " + trashedAt.formatted(date: .abbreviated, time: .shortened)
            )
        }
        return parts.joined(separator: " · ")
    }

    private func trashAccessibilityLabel(_ item: VaultTrashItem) -> String {
        var label = "\(item.displayName), \(item.kind.koreanTitle)"
        if let marker = viewModel.marker(for: item) {
            label += ", \(marker.kind.koreanTitle)"
        }
        return label
    }
}
