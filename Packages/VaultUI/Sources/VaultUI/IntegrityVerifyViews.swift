import SwiftUI
import VaultCore

/// 무결성 검사 화면입니다. 폴더를 고르고, 내려받을 양을 확인한 뒤 시작합니다.
struct IntegrityVerifyView: View {
    @Bindable var viewModel: IntegrityVerifyViewModel
    /// 검사할 폴더를 고를 때 씁니다.
    let browserViewModel: BrowserViewModel
    @State private var showsFolderPicker = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                VaultList {
                    targetSection
                    levelSection
                    runSection
                    summarySection
                    resultsSection
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    VaultList {
                        targetSection
                        levelSection
                        runSection
                        summarySection
                    }
                    .frame(maxWidth: 460)
                    VaultList {
                        resultsSection
                    }
                }
            }
        }
        .navigationTitle("무결성 검사")
        .sheet(isPresented: $showsFolderPicker) {
            IntegrityFolderPickerView(viewModel: browserViewModel) { viewModel.select($0) }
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

    private var targetSection: some View {
        Section {
            if let target = viewModel.target {
                Label(target.path, systemImage: target.isDirectory ? "folder.fill" : "doc.fill")
                    .accessibilityLabel("검사할 위치 \(target.path)")
            }
            Button(viewModel.target == nil ? "폴더 고르기" : "다른 폴더 고르기") {
                showsFolderPicker = true
            }
            .disabled(viewModel.isBusy)
        } header: {
            Text("검사할 위치")
        } footer: {
            Text("폴더를 고르면 그 안의 모든 폴더까지 검사해요. 읽기만 하고 보관함은 바꾸지 않아요.")
        }
    }

    private var levelSection: some View {
        Section("검사 수준") {
            ForEach(IntegrityVerifyLevel.allCases) { level in
                Button {
                    viewModel.level = level
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: viewModel.level == level ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(level.koreanTitle)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text(level.koreanDescription)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isBusy)
                .accessibilityLabel("\(level.koreanTitle), \(level.koreanDescription)")
                .accessibilityAddTraits(viewModel.level == level ? [.isSelected] : [])
            }
        }
    }

    private var runSection: some View {
        Section {
            switch viewModel.state {
            case .listing:
                ProgressView("파일을 찾는 중이에요… \(viewModel.foundCount)개")
                cancelButton
            case .confirming:
                confirmContent
            case .running:
                runningContent
                cancelButton
            case .idle, .completed, .cancelled, .failed:
                startContent
            }
        } footer: {
            if viewModel.state == .running {
                Text("이 화면을 닫아도 앱을 열어 두면 계속 검사해요. 앱을 닫거나 화면이 꺼지면 멈출 수 있어요.")
            }
        }
    }

    @ViewBuilder
    private var startContent: some View {
        Button {
            viewModel.start()
        } label: {
            Label("검사 시작", systemImage: "checkmark.shield")
        }
        .disabled(!viewModel.canStart)
        .accessibilityLabel("\(viewModel.level.koreanTitle) 시작")
        if viewModel.state == .cancelled {
            Text("검사를 취소했어요. 취소하기 전에 확인한 파일만 결과에 나와요.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var confirmContent: some View {
        Label(
            "파일 \(viewModel.foundCount)개를 확인하려면 데이터를 최대 \(byteText(viewModel.totalBytes)) 내려받아야 해요.",
            systemImage: "arrow.down.circle"
        )
        Text("셀룰러에서는 데이터 요금이 나올 수 있으니 Wi-Fi에서 하는 걸 권해요.")
            .font(.footnote)
            .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
        Button {
            viewModel.confirm()
        } label: {
            Label("내려받아 검사하기", systemImage: "checkmark.shield")
        }
        cancelButton
    }

    private var runningContent: some View {
        ProgressView(value: viewModel.progress) {
            Text("검사 중이에요…")
        } currentValueLabel: {
            Text(progressText)
        }
        .accessibilityLabel("검사 진행률")
        .accessibilityValue("\(Int(viewModel.progress * 100))퍼센트")
    }

    private var progressText: String {
        let files = "\(viewModel.checkedCount)/\(viewModel.foundCount)개"
        guard viewModel.totalBytes > 0 else { return files }
        return files + " · \(byteText(viewModel.receivedBytes)) / \(byteText(viewModel.totalBytes))"
    }

    private var cancelButton: some View {
        Button(role: .destructive) {
            viewModel.cancel()
        } label: {
            Label("검사 취소", systemImage: "xmark.circle")
        }
    }

    private func byteText(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}

// MARK: - 결과

private extension IntegrityVerifyView {
    @ViewBuilder
    var summarySection: some View {
        if let level = viewModel.lastRunLevel {
            Section {
                HStack(spacing: 12) {
                    ForEach(IntegrityVerifyStatus.allCases, id: \.self) { status in
                        summaryCell(status)
                    }
                }
                if viewModel.listing.unreadableNameCount > 0 {
                    Label(
                        "이름을 풀지 못한 항목 \(viewModel.listing.unreadableNameCount)개는 검사하지 못했어요.",
                        systemImage: "questionmark.circle"
                    )
                    .font(.footnote)
                }
                if !viewModel.results.isEmpty {
                    ShareLink(item: viewModel.exportText()) {
                        Label("전체 목록 내보내기", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityLabel("검사 결과 전체 목록 내보내기")
                }
            } header: {
                Text("\(level.koreanTitle) 결과")
            } footer: {
                Text(level.koreanCoverage + " 오류는 확인하지 못했다는 뜻이고, 손상이 아니에요.")
            }
        }
    }

    func summaryCell(_ status: IntegrityVerifyStatus) -> some View {
        VStack(spacing: 2) {
            Text("\(viewModel.count(status))")
                .font(.title3.bold())
                .foregroundStyle(statusColor(status))
            Text(status.koreanTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(status.koreanTitle) \(viewModel.count(status))개")
    }

    var resultsSection: some View {
        Section("검사 결과") {
            if viewModel.results.isEmpty {
                Text(
                    viewModel.state == .completed
                        ? "고른 위치에 검사할 파일이 없어요."
                        : "아직 검사 결과가 없어요. 폴더와 수준을 고르고 검사를 시작해 보세요."
                )
                .foregroundStyle(.secondary)
            } else {
                Picker("결과 필터", selection: $viewModel.resultFilter) {
                    ForEach(IntegrityVerifyViewModel.ResultFilter.allCases) { filter in
                        Text(filter.koreanTitle).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("검사 결과 필터")
                if viewModel.filteredResults.isEmpty {
                    Text("이 필터에 맞는 항목이 없어요.")
                        .foregroundStyle(.secondary)
                }
                ForEach(viewModel.filteredResults) { result in
                    resultRow(result)
                }
            }
        }
    }

    func resultRow(_ result: IntegrityVerifyResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: statusImage(result.status))
                .foregroundStyle(statusColor(result.status))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.path)
                if let detail = result.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(result.status.koreanTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(statusColor(result.status))
        }
        .accessibilityElement(children: .combine)
    }

    func statusImage(_ status: IntegrityVerifyStatus) -> String {
        switch status {
        case .ok: "checkmark.circle.fill"
        case .damaged: "xmark.octagon.fill"
        case .unchecked: "questionmark.circle.fill"
        }
    }

    func statusColor(_ status: IntegrityVerifyStatus) -> Color {
        switch status {
        case .ok: CloudVaultDesignTokens.success(for: colorScheme)
        case .damaged: CloudVaultDesignTokens.danger(for: colorScheme)
        case .unchecked: CloudVaultDesignTokens.warning(for: colorScheme)
        }
    }
}

/// 검사할 폴더를 고르는 시트입니다. 폴더를 열 때마다 그 안만 불러옵니다.
///
/// 보관함 전체를 실수로 검사하지 않도록 맨 위에서는 고를 수 없습니다.
private struct IntegrityFolderPickerView: View {
    let viewModel: BrowserViewModel
    let onSelect: (VaultBrowserItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var openedPaths: [String] = []

    var body: some View {
        NavigationStack(path: $openedPaths) {
            folderList(path: VaultPath.root)
                .navigationDestination(for: String.self) { folderList(path: $0) }
        }
    }

    private func folders(in path: String) -> [VaultBrowserItem] {
        viewModel.children(of: path)
            .filter { $0.isDirectory && !viewModel.isHidden($0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func folderList(path: String) -> some View {
        VaultList {
            Section {
                Text("검사할 폴더를 열고 '이 폴더 고르기'를 누르세요.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("폴더") {
                ForEach(folders(in: path)) { folder in
                    NavigationLink(value: folder.path) {
                        Label(folder.name, systemImage: "folder.fill")
                    }
                }
                switch viewModel.folderLoadStates[path] {
                case .loading:
                    ProgressView("불러오는 중…")
                case .failed:
                    Text("이 폴더를 불러오지 못했어요. 연결을 확인하고 다시 열어 주세요.")
                        .foregroundStyle(.secondary)
                default:
                    if folders(in: path).isEmpty {
                        Text("안에 폴더가 없어요.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(VaultPath.lastComponent(of: path))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("취소") { dismiss() }
            }
            if let folder = folders(in: VaultPath.parent(of: path)).first(where: { $0.path == path }) {
                ToolbarItem(placement: .confirmationAction) {
                    Button("이 폴더 고르기") {
                        onSelect(folder)
                        dismiss()
                    }
                }
            }
        }
        .task {
            if viewModel.folderLoadStates[path] != .loaded {
                await viewModel.loadFolderDirectly(path: path)
            }
        }
    }
}
