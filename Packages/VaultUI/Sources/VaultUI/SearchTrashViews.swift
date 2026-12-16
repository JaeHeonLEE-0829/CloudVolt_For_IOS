import SwiftUI
import VaultCore

/// 보관함 전체 검색 화면입니다. 범위 칩, 최근 검색어, 결과, 폴더 점프를 담습니다.
struct VaultSearchView: View {
    @Bindable var viewModel: SearchViewModel
    var onJump: (SearchJumpTarget) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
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
                resultsSection
            }
        }
        .navigationTitle("검색")
        .searchable(text: $viewModel.query, prompt: "파일 또는 폴더 이름 검색")
        .onSubmit(of: .search) {
            Task { await viewModel.search() }
        }
        .task { await viewModel.load() }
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
                                ? "다시 만들면 보관함 전체를 빠르게 검색할 수 있어요."
                                : "처음 한 번만 보관함의 이름을 모아요. 그동안에는 지금까지 모은 이름에서 찾아요."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if viewModel.indexStatus == .failed {
                        Button("다시 만들기") {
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

    private var scopeSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(viewModel.scopeOptions, id: \.koreanTitle) { option in
                        scopeChip(option)
                    }
                }
            }
            .accessibilityLabel("검색 범위")
        }
    }

    private func scopeChip(_ option: VaultSearchScope) -> some View {
        let isSelected = viewModel.scope == option
        return Button {
            Task { await viewModel.selectScope(option) }
        } label: {
            Text(option.koreanTitle)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected
                        ? CloudVaultDesignTokens.primaryAccent
                        : Color.secondary.opacity(0.15),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.koreanTitle) 범위")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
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

    private func showInVault(_ result: VaultSearchResult) {
        Task { await viewModel.recordQuery() }
        viewModel.jump(to: result)
        if let target = viewModel.consumeJump() {
            onJump(target)
        }
        dismiss()
    }

    private var resultsSection: some View {
        Section("검색 결과") {
            if viewModel.isSearching {
                HStack {
                    ProgressView()
                    Text("검색 중이에요…")
                        .foregroundStyle(.secondary)
                }
            } else if viewModel.results.isEmpty {
                ContentUnavailableView {
                    Label("결과 없음", systemImage: "magnifyingglass")
                } description: {
                    Text("다른 검색어로 다시 시도해 보세요.")
                }
            } else {
                ForEach(viewModel.results) { result in
                    Button {
                        showInVault(result)
                    } label: {
                        searchResultRow(result)
                    }
                    .contextMenu {
                        Button {
                            showInVault(result)
                        } label: {
                            Label("보관함으로 이동", systemImage: "folder")
                        }
                    }
                    .accessibilityLabel(
                        "\(result.item.name), \(result.item.kind.koreanTitle), "
                            + "위치 \(VaultPath.parent(of: result.item.path))"
                    )
                    .accessibilityHint("두 번 탭하면 원래 폴더로 이동해요")
                }
            }
        }
    }

    private func searchResultRow(_ result: VaultSearchResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: result.item.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(result.item.kind.tintColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.item.name)
                    .foregroundStyle(.primary)
                Text(VaultPath.parent(of: result.item.path))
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
}

/// Google Drive 휴지통 화면입니다. 선택 복원/영구 삭제/비우기를 담습니다.
struct VaultTrashView: View {
    @Bindable var viewModel: TrashViewModel

    var body: some View {
        List {
            if viewModel.showsSampleDataBanner {
                Section {
                    SampleDataBannerView()
                        .listRowInsets(EdgeInsets())
                }
            }
            if viewModel.isTruncated || viewModel.undecryptableCount > 0 {
                Section {
                    if viewModel.isTruncated {
                        Label(
                            "항목이 많아 최근 \(viewModel.items.count)개만 표시해요. 전체 \(viewModel.totalCount)개예요.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.footnote)
                    }
                    if viewModel.undecryptableCount > 0 {
                        Label(
                            "복호화할 수 없는 항목이 \(viewModel.undecryptableCount)개 있어요. "
                                + "다른 비밀번호로 만든 항목일 수 있어요.",
                            systemImage: "lock.trianglebadge.exclamationmark"
                        )
                        .font(.footnote)
                    }
                }
            }
            Section {
                if viewModel.isLoading, viewModel.items.isEmpty {
                    HStack {
                        ProgressView()
                        Text("휴지통을 불러오는 중이에요…")
                            .foregroundStyle(.secondary)
                    }
                } else if viewModel.items.isEmpty {
                    ContentUnavailableView {
                        Label("휴지통이 비어 있어요", systemImage: "trash")
                    } description: {
                        Text("삭제한 항목이 여기에 표시돼요.")
                    }
                } else {
                    ForEach(viewModel.items) { item in
                        trashRow(item)
                    }
                }
            } footer: {
                if let notice = viewModel.noticeMessage {
                    Text(notice)
                }
            }
        }
        .navigationTitle("휴지통")
        .toolbar { trashToolbar }
        .task { await viewModel.load() }
        .refreshable { await viewModel.load() }
        .confirmationDialog(
            "선택한 항목을 영구 삭제할까요?",
            isPresented: $viewModel.showsDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("영구 삭제", role: .destructive) {
                Task { await viewModel.confirmDeleteSelected() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("영구 삭제한 항목은 되돌릴 수 없어요.")
        }
        .confirmationDialog(
            "휴지통을 비울까요?",
            isPresented: $viewModel.showsEmptyConfirmation,
            titleVisibility: .visible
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
            .disabled(!viewModel.hasSelection)
            .accessibilityLabel("선택한 항목 복원")
            Button(role: .destructive) {
                viewModel.requestDeleteSelected()
            } label: {
                Label("선택 삭제", systemImage: "trash")
            }
            .disabled(!viewModel.hasSelection)
            .accessibilityLabel("선택한 항목 영구 삭제")
            Button(role: .destructive) {
                viewModel.requestEmptyTrash()
            } label: {
                Label("휴지통 비우기", systemImage: "trash.slash")
            }
            .disabled(viewModel.items.isEmpty)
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
            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(item.kind.tintColor)
                .accessibilityHidden(true)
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

/// 더보기 탭입니다. 검색과 휴지통 진입점을 제공합니다.
struct VaultMoreView: View {
    @Bindable var searchViewModel: SearchViewModel
    @Bindable var trashViewModel: TrashViewModel
    let safetyViewModel: SafetyViewModel
    let browserViewModel: BrowserViewModel
    var onJump: (SearchJumpTarget) -> Void
    var playbackCacheActions: PlaybackCacheSettingsActions?
    /// 지금 설치된 앱의 버전·빌드·커밋입니다.
    var appBuildInfo = AppBuildInfo(infoDictionary: Bundle.main.infoDictionary)

    var body: some View {
        List {
            Section {
                NavigationLink {
                    VaultSearchView(viewModel: searchViewModel, onJump: onJump)
                } label: {
                    Label("검색", systemImage: "magnifyingglass")
                }
                .accessibilityLabel("보관함 검색 열기")
                NavigationLink {
                    VaultTrashView(viewModel: trashViewModel)
                } label: {
                    Label("휴지통", systemImage: "trash")
                }
                .accessibilityLabel("Google Drive 휴지통 열기")
            }
            Section {
                NavigationLink {
                    SafetyView(
                        viewModel: safetyViewModel,
                        page: .settings,
                        playbackCacheActions: playbackCacheActions
                    )
                } label: {
                    Label("설정", systemImage: "gearshape")
                }
                NavigationLink {
                    SafetyView(viewModel: safetyViewModel, page: .connection)
                } label: {
                    Label("연결 설정", systemImage: "link")
                }
            }
            Section {
                NavigationLink {
                    ArchiveExtractView()
                } label: {
                    Label("압축 해제", systemImage: "archivebox")
                }
                if let integrity = browserViewModel.integrity {
                    NavigationLink {
                        IntegrityVerifyView(viewModel: integrity, browserViewModel: browserViewModel)
                    } label: {
                        Label("무결성 검사", systemImage: "checkmark.shield")
                    }
                }
            } header: {
                Text("도구")
            } footer: {
                Text("MEGA에서 가져오기는 PC 버전에서만 할 수 있어요.")
            }
            Section("앱 정보") {
                LabeledContent("버전", value: appBuildInfo.displayText)
                    .textSelection(.enabled)
                    .accessibilityLabel("앱 버전 \(appBuildInfo.displayText)")
            }
        }
        .navigationTitle("더보기")
    }
}
