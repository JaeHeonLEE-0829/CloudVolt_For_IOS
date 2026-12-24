import SwiftUI
import VaultCore

/// 보관함의 압축 파일 하나를 푸는 시트입니다(이슈 #37).
struct ArchiveExtractView: View {
    @State private var viewModel: ArchiveExtractViewModel
    @State private var loadAttempt = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    init(item: VaultBrowserItem, actions: ArchiveExtractActions) {
        _viewModel = State(initialValue: ArchiveExtractViewModel(item: item, actions: actions))
    }

    var body: some View {
        NavigationStack {
            VaultList {
                statusSection
                if viewModel.startedFileCount == nil {
                    optionsSection
                }
                previewSection
            }
            .navigationTitle("압축 풀기")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                        .disabled(viewModel.isExtracting)
                }
            }
        }
        .interactiveDismissDisabled(viewModel.isExtracting)
        // 다시 시도도 이 작업으로 돌려, 화면을 닫으면 받기가 함께 멈춥니다.
        .task(id: "\(viewModel.encoding.rawValue)-\(loadAttempt)") { await viewModel.loadEntries() }
        .onDisappear { viewModel.close() }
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

    private var statusSection: some View {
        Section {
            LabeledContent("압축 파일", value: viewModel.item.name)
            LabeledContent("크기", value: Self.sizeText(viewModel.item.size))
            if let count = viewModel.startedFileCount {
                Label(
                    count == 0
                        ? "빈 폴더만 있어서 폴더만 만들었어요."
                        : "파일 \(count)개를 올리기 시작했어요. 전송 탭에서 확인해 주세요.",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
            } else if let progress = viewModel.progress {
                ProgressView(value: progress.fraction) {
                    Text(progress.step.koreanTitle)
                }
            } else if let issue = viewModel.issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
                if viewModel.entries.isEmpty {
                    Button("다시 시도") {
                        loadAttempt += 1
                    }
                }
            }
            if viewModel.openedWithSavedPassword {
                Label("저장한 비밀번호로 열었어요.", systemImage: "key.fill")
            }
            if let passwordIssue = viewModel.passwordIssue {
                Label(passwordIssue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
            }
            if viewModel.needsPassword {
                passwordFields
            }
            if viewModel.isExtracting {
                Button("풀기 취소", role: .destructive) { viewModel.cancel() }
            } else if viewModel.startedFileCount == nil {
                Button {
                    viewModel.start()
                } label: {
                    Label("압축 풀기 시작", systemImage: "archivebox")
                }
                .disabled(!viewModel.canStart)
            }
        }
    }

    private var passwordFields: some View {
        Group {
            ArchivePasswordField(password: $viewModel.password)
                .onSubmit { viewModel.start() }
            Toggle("이 비밀번호 저장", isOn: $viewModel.savesPassword)
                .accessibilityHint("다음에 같은 비밀번호로 잠긴 압축 파일을 바로 열어요")
            if viewModel.savesPassword {
                TextField("비밀번호 이름", text: $viewModel.passwordName)
            }
        }
        .disabled(viewModel.isExtracting)
    }

    private var optionsSection: some View {
        Section {
            Picker("파일명 인코딩", selection: $viewModel.encoding) {
                ForEach(ArchiveNameEncoding.allCases, id: \.self) { encoding in
                    Text(encoding.koreanTitle).tag(encoding)
                }
            }
            .accessibilityHint("한글이나 일본어 파일명이 깨지면 바꿔 보세요")
            Picker("폴더 감싸기", selection: $viewModel.folderChoice) {
                ForEach(ArchiveFolderChoice.allCases) { choice in
                    Text(choice.koreanTitle).tag(choice)
                }
            }
            if viewModel.folderChoice == .customName {
                TextField("만들 폴더 이름", text: $viewModel.customFolderName)
            }
            if let plan = viewModel.plan {
                LabeledContent("풀 위치", value: plan.targetFolderName ?? "압축 파일이 있는 폴더")
            }
        } header: {
            Text("옵션")
        } footer: {
            Text("같은 이름이 있으면 덮어쓰지 않고 새 이름으로 풀어요. 원본 압축 파일은 그대로 남아요.")
        }
        .disabled(viewModel.isLoading || viewModel.isExtracting)
    }

    @ViewBuilder
    private var previewSection: some View {
        if !viewModel.entries.isEmpty {
            Section {
                ForEach(Array(viewModel.entries.enumerated()), id: \.offset) { _, entry in
                    previewRow(entry)
                }
            } header: {
                Text("항목 \(viewModel.entries.count)개")
            } footer: {
                if let plan = viewModel.plan {
                    Text("풀면 \(Self.sizeText(plan.totalExpandedBytes))예요.")
                }
            }
        }
    }

    private func previewRow(_ entry: ArchiveEntrySummary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                .accessibilityLabel(entry.isDirectory ? "폴더" : "파일")
            Text(entry.path)
            Spacer()
            if entry.isEncrypted {
                Image(systemName: "lock.fill")
                    .accessibilityLabel("암호 걸림")
            }
            if !entry.isDirectory {
                Text(Self.sizeText(entry.uncompressedSize))
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private static func sizeText(_ byteCount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }
}
