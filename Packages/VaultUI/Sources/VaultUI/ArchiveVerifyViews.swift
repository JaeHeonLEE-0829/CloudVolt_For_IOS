// swiftlint:disable type_body_length
import SwiftUI

// M7 두 화면입니다. iPhone(compact)은 한 열 목록, iPad(regular)는 두 열로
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
        // 실제 보관함에 연결하기 전까지는 샘플 결과임을 알립니다.
        .safeAreaInset(edge: .top) { SampleDataBannerView() }
        .task {
            if usesMockSource, viewModel.source == nil {
                viewModel.configure(source: ArchiveVerifyMockData.archiveSource)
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

#Preview("압축 해제") {
    NavigationStack { ArchiveExtractView() }
}

// swiftlint:enable type_body_length
