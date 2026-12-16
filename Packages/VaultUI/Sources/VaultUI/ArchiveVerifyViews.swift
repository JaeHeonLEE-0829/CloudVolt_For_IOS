import SwiftUI

// iPhone(compact)은 한 열 목록, iPad(regular)는 두 열로
// 적응합니다. 기본 생성자는 목 데이터로 동작하고, 실연동은 코디네이터가
// 액션을 채운 뷰 모델을 주입합니다.

/// 무결성 검증 화면입니다. 수준 선택·실행/취소·요약·목록·내보내기를 담습니다.
public struct IntegrityVerifyView: View {
    @Bindable var viewModel: IntegrityVerifyViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    public init(viewModel: IntegrityVerifyViewModel) {
        self.viewModel = viewModel
    }

    public init() {
        self.init(viewModel: ArchiveVerifyMockData.integrityViewModel())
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
        // 실제 보관함에 연결하기 전까지는 샘플 결과임을 알립니다.
        .safeAreaInset(edge: .top) { SampleDataBannerView() }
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

#Preview("무결성 검증") {
    NavigationStack { IntegrityVerifyView() }
}
