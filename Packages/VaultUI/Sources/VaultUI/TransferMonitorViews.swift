import SwiftUI
import VaultCore

/// iPad 다중 창용 전송 모니터입니다. 통계와 활성 파일(최대 32개)을 보여줍니다.
public struct TransferMonitorView: View {
    @Bindable var viewModel: TransferViewModel

    @Environment(\.colorScheme) private var colorScheme

    public init(viewModel: TransferViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        List {
            Section("요약") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(viewModel.snapshot.isPaused ? "일시정지됨" : "전송 중")
                            .font(.headline)
                        Spacer()
                        Text("\(Int((viewModel.overallProgress * 100).rounded()))%")
                            .font(.headline.monospacedDigit())
                    }
                    ProgressView(value: viewModel.overallProgress)
                        .tint(CloudVaultDesignTokens.primaryAccent(for: colorScheme))
                        .accessibilityLabel("전체 전송 진행률")
                        .accessibilityValue(
                            "\(Int((viewModel.overallProgress * 100).rounded()))퍼센트"
                        )
                    HStack(spacing: 12) {
                        Label(viewModel.speedText, systemImage: "gauge.with.dots.needle.33percent")
                        Label(viewModel.etaText, systemImage: "clock")
                        Label(
                            "성능 \(viewModel.perfLevel.koreanTitle)",
                            systemImage: "bolt.fill"
                        )
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("통계") {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 140), spacing: 12)],
                    spacing: 12
                ) {
                    statCard(
                        title: "완료",
                        value: "\(viewModel.statistics.completedCount)개",
                        systemImage: "checkmark.circle.fill",
                        color: CloudVaultDesignTokens.success(for: colorScheme)
                    )
                    statCard(
                        title: "실패",
                        value: "\(viewModel.statistics.failedCount)개",
                        systemImage: "exclamationmark.circle.fill",
                        color: CloudVaultDesignTokens.danger(for: colorScheme)
                    )
                    statCard(
                        title: "건너뜀",
                        value: "\(viewModel.statistics.skippedCount)개",
                        systemImage: "forward.circle.fill",
                        color: .secondary
                    )
                    statCard(
                        title: "취소",
                        value: "\(viewModel.statistics.cancelledCount)개",
                        systemImage: "xmark.circle.fill",
                        color: .secondary
                    )
                    statCard(
                        title: "업로드한 양",
                        value: ByteCountFormatter.string(
                            fromByteCount: viewModel.statistics.uploadedBytes,
                            countStyle: .file
                        ),
                        systemImage: "arrow.up.circle.fill",
                        color: CloudVaultDesignTokens.primaryAccent(for: colorScheme)
                    )
                    statCard(
                        title: "다운로드한 양",
                        value: ByteCountFormatter.string(
                            fromByteCount: viewModel.statistics.downloadedBytes,
                            countStyle: .file
                        ),
                        systemImage: "arrow.down.circle.fill",
                        color: CloudVaultDesignTokens.primaryAccent(for: colorScheme)
                    )
                }
                .padding(.vertical, 4)
                .listRowSeparator(.hidden)
            }

            Section("전송 중인 파일 (최대 32개)") {
                if viewModel.activeItems.isEmpty {
                    Text("지금 전송 중인 파일이 없어요.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.activeItems) { item in
                        TransferItemRow(viewModel: viewModel, item: item)
                    }
                }
            }
        }
        .navigationTitle("전송 모니터")
        .task {
            await viewModel.refresh()
        }
    }

    private func statCard(
        title: String,
        value: String,
        systemImage: String,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(color)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            Color.secondary.opacity(0.1),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(value)")
    }
}
