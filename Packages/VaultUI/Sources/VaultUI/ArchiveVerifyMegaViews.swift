// swiftlint:disable file_length type_body_length opening_brace
import SwiftUI

// M7 세 화면입니다. iPhone(compact)은 한 열 목록, iPad(regular)는 두 열로
// 적응합니다. 기본 생성자는 목 데이터로 동작하고, 실연동은 코디네이터가
// 액션을 채운 뷰 모델을 주입합니다.

/// 압축 해제 화면입니다. 단계·미리보기·인코딩·암호·폴더 감싸기·원본 처리·
/// 충돌 정책을 한곳에서 정하고 시작합니다.
public struct ArchiveExtractView: View {
    @Bindable var viewModel: ArchiveExtractViewModel
    /// 기본 생성자(목 데이터)인지 여부입니다.
    private let usesMockSource: Bool
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(viewModel: ArchiveExtractViewModel) {
        self.viewModel = viewModel
        usesMockSource = false
    }

    public init() {
        viewModel = ArchiveExtractViewModel()
        usesMockSource = true
    }

    public var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                List {
                    headerSection
                    previewSection
                    optionsSection
                    passwordSection
                    actionSection
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    List {
                        headerSection
                        optionsSection
                        passwordSection
                        actionSection
                    }
                    .frame(maxWidth: 460)
                    List {
                        previewSection
                    }
                }
            }
        }
        .navigationTitle("압축 해제")
        .task {
            if usesMockSource, viewModel.source == nil {
                viewModel.configure(source: ArchiveVerifyMegaMockData.archiveSource)
            }
            if viewModel.source != nil, !viewModel.previewLoaded {
                await viewModel.loadPreview()
            }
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

    private var headerSection: some View {
        Section {
            if let source = viewModel.source {
                LabeledContent("압축 파일", value: source.name)
                LabeledContent(
                    "크기",
                    value: ByteCountFormatter.string(
                        fromByteCount: source.sizeBytes,
                        countStyle: .file
                    )
                )
            } else {
                Label("선택한 압축 파일이 없어요.", systemImage: "archivebox")
                    .foregroundStyle(.secondary)
            }
            phaseStepper
            if viewModel.phase.isRunning || viewModel.phase == .completed {
                ProgressView(value: viewModel.progress) {
                    Text(viewModel.phase.koreanTitle)
                } currentValueLabel: {
                    Text(viewModel.currentEntryName ?? "\(Int(viewModel.progress * 100))%")
                }
                .accessibilityLabel("압축 해제 진행률")
                .accessibilityValue("\(Int(viewModel.progress * 100))퍼센트, \(viewModel.phase.koreanTitle)")
            }
            if let notice = viewModel.noticeMessage {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(CloudVaultDesignTokens.success)
            }
        }
    }

    private var phaseStepper: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ArchiveExtractPhase.pipeline, id: \.self) { phase in
                    phaseChip(phase)
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityLabel("해제 단계, 현재 \(viewModel.phase.koreanTitle)")
    }

    private func phaseChip(_ phase: ArchiveExtractPhase) -> some View {
        let currentIndex = viewModel.phase.pipelineIndex
        let chipIndex = phase.pipelineIndex ?? 0
        let isDone = viewModel.phase == .completed
            || (currentIndex.map { chipIndex < $0 } ?? false)
        let isCurrent = viewModel.phase == phase
        return Label(
            phase.koreanTitle,
            systemImage: isDone ? "checkmark.circle.fill" : "circle"
        )
        .font(.caption.weight(isCurrent ? .semibold : .regular))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            isCurrent
                ? CloudVaultDesignTokens.primaryAccent.opacity(0.18)
                : Color.secondary.opacity(0.12),
            in: Capsule()
        )
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    private var previewSection: some View {
        Section("항목 미리보기") {
            if viewModel.isLoadingPreview {
                HStack {
                    ProgressView()
                    Text("압축 파일 내용을 읽는 중이에요…")
                        .foregroundStyle(.secondary)
                }
            } else if viewModel.entries.isEmpty {
                Text("아직 불러온 항목이 없어요.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.entries) { entry in
                    previewRow(entry)
                }
                LabeledContent(
                    "전체 크기",
                    value: ByteCountFormatter.string(
                        fromByteCount: viewModel.totalEntryBytes,
                        countStyle: .file
                    )
                )
            }
        }
    }

    private func previewRow(_ entry: ArchivePreviewEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.path)
                if !entry.isSafePath {
                    Text("안전하지 않은 경로라 해제를 막았어요.")
                        .font(.caption)
                        .foregroundStyle(CloudVaultDesignTokens.danger)
                }
            }
            Spacer()
            if entry.isEncrypted {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("암호 걸린 항목")
            }
            if !entry.isDirectory {
                Text(
                    ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(
            "\(entry.path), \(entry.isDirectory ? "폴더" : "파일")"
                + (entry.isEncrypted ? ", 암호 걸림" : "")
        )
    }

    private var optionsSection: some View {
        Section("해제 옵션") {
            Picker("파일명 인코딩", selection: $viewModel.encoding) {
                ForEach(ArchiveFilenameEncoding.allCases) { encoding in
                    Text(encoding.koreanTitle).tag(encoding)
                }
            }
            .accessibilityHint("한글이나 일본어 파일명이 깨지면 바꿔 보세요")
            Picker("폴더 감싸기", selection: $viewModel.wrapMode) {
                ForEach(ArchiveFolderWrapMode.allCases) { mode in
                    Text(mode.koreanTitle).tag(mode)
                }
            }
            if viewModel.wrapMode == .customName {
                TextField("만들 폴더 이름", text: $viewModel.customFolderName)
                    .accessibilityLabel("만들 폴더 이름")
            }
            LabeledContent(
                "풀 위치",
                value: viewModel.destinationFolderName ?? "현재 폴더"
            )
            Picker("원본 처리", selection: $viewModel.originalDisposition) {
                ForEach(ArchiveOriginalDisposition.allCases) { disposition in
                    Text(disposition.koreanTitle).tag(disposition)
                }
            }
            .accessibilityHint("휴지통 이동은 업로드가 끝난 뒤에만 해요")
            Picker("같은 이름이 있으면", selection: $viewModel.conflictPolicy) {
                ForEach(ArchiveConflictPolicy.allCases) { policy in
                    Text(policy.koreanTitle).tag(policy)
                }
            }
        }
    }

    @ViewBuilder
    private var passwordSection: some View {
        if viewModel.requiresPassword {
            Section {
                SecureField("압축 비밀번호", text: $viewModel.password)
                    .textContentType(.password)
                    .accessibilityLabel("압축 비밀번호")
                    .accessibilityHint("입력한 비밀번호는 화면과 로그에 표시되지 않아요")
                Toggle("이 암호 저장", isOn: $viewModel.savePasswordToVault)
                    .accessibilityHint("켜면 비밀번호 금고에 암호화해 저장해요")
            } header: {
                Text("암호")
            } footer: {
                Text("비밀번호는 이 기기의 비밀번호 금고에만 저장되며, 로그에 남기지 않아요.")
            }
        }
    }

    private var actionSection: some View {
        Section {
            ForEach(viewModel.validationIssues, id: \.self) { issue in
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(CloudVaultDesignTokens.warning)
            }
            if viewModel.phase.isRunning {
                Button(role: .destructive) {
                    viewModel.cancel()
                } label: {
                    Label("해제 취소", systemImage: "xmark.circle")
                }
                .accessibilityLabel("압축 해제 취소")
            } else {
                Button {
                    viewModel.start()
                } label: {
                    Label("압축 풀기 시작", systemImage: "archivebox")
                }
                .disabled(!viewModel.canStart)
                .accessibilityLabel("압축 풀기 시작")
                .accessibilityHint(
                    viewModel.canStart ? "" : "위의 안내를 먼저 해결해 주세요"
                )
            }
        }
    }
}

/// 무결성 검증 화면입니다. 수준 선택·실행/취소·요약·목록·내보내기를 담습니다.
public struct IntegrityVerifyView: View {
    @Bindable var viewModel: IntegrityVerifyViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    public init(viewModel: IntegrityVerifyViewModel) {
        self.viewModel = viewModel
    }

    public init() {
        self.init(viewModel: ArchiveVerifyMegaMockData.integrityViewModel())
    }

    public var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                List {
                    levelSection
                    runSection
                    summarySection
                    resultsSection
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    List {
                        levelSection
                        runSection
                        summarySection
                    }
                    .frame(maxWidth: 460)
                    List {
                        resultsSection
                    }
                }
            }
        }
        .navigationTitle("무결성 검증")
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

    private var levelSection: some View {
        Section("검증 수준") {
            ForEach(IntegrityVerifyLevel.allCases) { level in
                Button {
                    viewModel.level = level
                } label: {
                    HStack(spacing: 12) {
                        Image(
                            systemName: viewModel.level == level
                                ? "checkmark.circle.fill" : "circle"
                        )
                        .foregroundStyle(CloudVaultDesignTokens.primaryAccent(for: colorScheme))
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
                .disabled(viewModel.isRunning)
                .accessibilityLabel("\(level.koreanTitle), \(level.koreanDescription)")
                .accessibilityAddTraits(viewModel.level == level ? [.isSelected] : [])
            }
        }
    }

    private var runSection: some View {
        Section {
            if viewModel.isRunning {
                ProgressView(value: viewModel.progress) {
                    Text("검증 중이에요…")
                } currentValueLabel: {
                    Text(
                        viewModel.currentPath
                            ?? "\(viewModel.checkedCount)/\(viewModel.totalCount)개"
                    )
                }
                .accessibilityLabel("검증 진행률")
                .accessibilityValue("\(Int(viewModel.progress * 100))퍼센트")
                Button(role: .destructive) {
                    viewModel.cancel()
                } label: {
                    Label("검증 취소", systemImage: "xmark.circle")
                }
                .accessibilityLabel("무결성 검증 취소")
            } else {
                Button {
                    viewModel.run()
                } label: {
                    Label("검증 시작", systemImage: "checkmark.shield")
                }
                .disabled(!viewModel.canRun)
                .accessibilityLabel("\(viewModel.level.koreanTitle) 검증 시작")
                if viewModel.state == .cancelled {
                    Text("검증을 취소했어요. 이전 결과가 있으면 그대로 보여줘요.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var summarySection: some View {
        if !viewModel.results.isEmpty {
            Section("결과 요약") {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 76), spacing: 12)],
                    spacing: 12
                ) {
                    summaryCell(title: "정상", count: viewModel.summary.okCount, status: .ok)
                    summaryCell(title: "누락", count: viewModel.summary.missingCount, status: .missing)
                    summaryCell(title: "불일치", count: viewModel.summary.mismatchCount, status: .mismatch)
                    summaryCell(title: "오류", count: viewModel.summary.errorCount, status: .error)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    "정상 \(viewModel.summary.okCount)개, 누락 \(viewModel.summary.missingCount)개, "
                        + "불일치 \(viewModel.summary.mismatchCount)개, 오류 \(viewModel.summary.errorCount)개"
                )
                ShareLink(item: viewModel.exportText()) {
                    Label("전체 목록 내보내기", systemImage: "square.and.arrow.up")
                }
                .accessibilityLabel("검증 결과 전체 목록 내보내기")
            }
        }
    }

    private func summaryCell(title: String, count: Int, status: IntegrityResultStatus) -> some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(.title3.bold())
                .foregroundStyle(statusColor(status))
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private var resultsSection: some View {
        Section("검증 결과") {
            if viewModel.results.isEmpty {
                Text("아직 검증 결과가 없어요. 수준을 고르고 검증을 시작해 보세요.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("결과 필터", selection: $viewModel.resultFilter) {
                    ForEach(IntegrityVerifyViewModel.ResultFilter.allCases) { filter in
                        Text(filter.koreanTitle).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("검증 결과 필터")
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

    private func resultRow(_ result: IntegrityResultEntry) -> some View {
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
        .accessibilityLabel(
            "\(result.path), \(result.status.koreanTitle)"
                + (result.detail.map { ", \($0)" } ?? "")
        )
    }

    private func statusImage(_ status: IntegrityResultStatus) -> String {
        switch status {
        case .ok: "checkmark.circle.fill"
        case .missing: "questionmark.circle.fill"
        case .mismatch: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func statusColor(_ status: IntegrityResultStatus) -> Color {
        switch status {
        case .ok: CloudVaultDesignTokens.success(for: colorScheme)
        case .missing, .mismatch: CloudVaultDesignTokens.warning(for: colorScheme)
        case .error: CloudVaultDesignTokens.danger(for: colorScheme)
        }
    }
}

/// MEGA 마이그레이션 화면입니다. 연결·선택·옵션·일시정지/재개·할당량 대기·
/// 실패 재시도를 담습니다.
public struct MegaMigrationView: View {
    @Bindable var viewModel: MegaMigrationViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(viewModel: MegaMigrationViewModel) {
        self.viewModel = viewModel
    }

    public init() {
        self.init(viewModel: ArchiveVerifyMegaMockData.megaViewModel())
    }

    public var body: some View {
        Group {
            if horizontalSizeClass == .compact {
                List {
                    connectionSection
                    optionsSection
                    itemsSection
                    actionSection
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    List {
                        connectionSection
                        optionsSection
                        actionSection
                    }
                    .frame(maxWidth: 460)
                    List {
                        itemsSection
                    }
                }
            }
        }
        .navigationTitle("MEGA 마이그레이션")
        .task { await viewModel.refresh() }
        .refreshable { await viewModel.refresh() }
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

    private var connectionSection: some View {
        Section("MEGA 연결") {
            HStack(spacing: 12) {
                Image(
                    systemName: viewModel.isConnected
                        ? "checkmark.circle.fill" : "circle.dashed"
                )
                .foregroundStyle(
                    viewModel.isConnected
                        ? CloudVaultDesignTokens.success
                        : Color.secondary
                )
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.connection.koreanTitle)
                        .font(.headline)
                    if let accountLabel = viewModel.snapshot.accountLabel {
                        Text(accountLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if viewModel.isConnected {
                    Button("연결 해제", role: .destructive) {
                        Task { await viewModel.disconnect() }
                    }
                    .accessibilityLabel("MEGA 연결 해제")
                } else {
                    Button("연결하기") {
                        Task { await viewModel.connect() }
                    }
                    .disabled(viewModel.isBusy || viewModel.connection == .connecting)
                    .accessibilityLabel("MEGA 계정 연결하기")
                }
            }
            if let quotaText = viewModel.quotaWaitText() {
                Label(quotaText, systemImage: "hourglass")
                    .font(.footnote)
                    .foregroundStyle(CloudVaultDesignTokens.warning)
                    .accessibilityLabel(quotaText)
            }
            if viewModel.isMigrating || viewModel.isPaused {
                ProgressView(value: viewModel.overallProgress) {
                    Text(viewModel.isPaused ? "일시정지됨" : "가져오는 중이에요…")
                } currentValueLabel: {
                    Text("\(Int(viewModel.overallProgress * 100))%")
                }
                .accessibilityLabel("마이그레이션 전체 진행률")
                .accessibilityValue("\(Int(viewModel.overallProgress * 100))퍼센트")
            }
        }
    }

    private var optionsSection: some View {
        Section {
            Toggle("폴더만 보기", isOn: $viewModel.foldersOnly)
                .accessibilityHint("켜면 폴더만 목록에 보여줘요")
            Toggle("루트 파일만 보기", isOn: $viewModel.rootFilesOnly)
                .accessibilityHint("켜면 루트 바로 아래 파일만 목록에 보여줘요")
            HStack {
                Button("보이는 항목 모두 선택") {
                    viewModel.selectAllVisible()
                }
                .accessibilityLabel("보이는 MEGA 항목 모두 선택")
                Spacer()
                Button("선택 해제") {
                    viewModel.clearSelection()
                }
                .disabled(viewModel.selectedIDs.isEmpty)
                .accessibilityLabel("MEGA 항목 선택 모두 해제")
            }
            LabeledContent("선택한 항목", value: "\(viewModel.selectedIDs.count)개")
        } header: {
            Text("선택 옵션")
        } footer: {
            Text("두 옵션을 함께 켜면 폴더와 루트 파일을 함께 보여줘요.")
        }
    }

    private var itemsSection: some View {
        Section("MEGA 항목") {
            if !viewModel.isConnected {
                Text("MEGA를 연결하면 가져올 항목이 여기에 표시돼요.")
                    .foregroundStyle(.secondary)
            } else if viewModel.visibleItems.isEmpty {
                Text("조건에 맞는 항목이 없어요. 옵션을 바꿔 보세요.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.visibleItems) { item in
                    itemRow(item)
                }
            }
        }
    }

    private func itemRow(_ item: MegaMigrationItem) -> some View {
        let isSelected = viewModel.selectedIDs.contains(item.id)
        return HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                .accessibilityHidden(true)
            Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                Text("\(item.path) · \(item.state.koreanTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if item.state == .running || item.state == .paused
                    || item.state == .waitingQuota
                {
                    ProgressView(value: item.progress)
                        .accessibilityLabel("\(item.name) 진행률")
                        .accessibilityValue("\(Int(item.progress * 100))퍼센트")
                }
                if let errorMessage = item.errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(CloudVaultDesignTokens.danger)
                }
            }
            Spacer()
            if !item.isDirectory {
                Text(
                    ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file)
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if item.state == .failed {
                Button("다시 시도") {
                    Task { await viewModel.retry(item: item) }
                }
                .font(.caption)
                .accessibilityLabel("\(item.name) 다시 시도")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { viewModel.toggleSelection(item) }
        .accessibilityLabel(
            "\(item.name), \(item.isDirectory ? "폴더" : "파일"), \(item.state.koreanTitle)"
        )
        .accessibilityHint("두 번 탭하면 선택하거나 선택을 해제해요")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var actionSection: some View {
        Section {
            Button {
                Task { await viewModel.startMigration() }
            } label: {
                Label("선택 항목 가져오기", systemImage: "arrow.down.circle")
            }
            .disabled(!viewModel.canStart)
            .accessibilityLabel("선택한 MEGA 항목 가져오기 시작")
            if viewModel.isPaused {
                Button {
                    Task { await viewModel.resume() }
                } label: {
                    Label("재개", systemImage: "play.circle")
                }
                .accessibilityLabel("마이그레이션 재개")
            } else {
                Button {
                    Task { await viewModel.pause() }
                } label: {
                    Label("일시정지", systemImage: "pause.circle")
                }
                .disabled(!viewModel.isConnected || !viewModel.isMigrating)
                .accessibilityLabel("마이그레이션 일시정지")
            }
            Button {
                Task { await viewModel.retryFailed() }
            } label: {
                Label(
                    "실패 항목 다시 시도 (\(viewModel.failedItems.count)개)",
                    systemImage: "arrow.clockwise"
                )
            }
            .disabled(!viewModel.isConnected || viewModel.failedItems.isEmpty)
            .accessibilityLabel("실패한 MEGA 항목 모두 다시 시도")
        } footer: {
            Text("가져온 항목은 보관함에 암호화해 저장돼요. 할당량 대기는 자동으로 재개돼요.")
        }
    }
}

#Preview("압축 해제") {
    NavigationStack { ArchiveExtractView() }
}

#Preview("무결성 검증") {
    NavigationStack { IntegrityVerifyView() }
}

#Preview("MEGA 마이그레이션") {
    NavigationStack { MegaMigrationView() }
}

// swiftlint:enable type_body_length opening_brace
