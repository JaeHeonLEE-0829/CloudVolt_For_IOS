import SwiftUI
import VaultCore

/// 전송 큐 화면입니다. 배치 섹션, 제어, 성능·속도 설정을 담습니다.
public struct TransferListView: View {
    @Bindable var viewModel: TransferViewModel

    @Environment(\.colorScheme) var colorScheme
    @State var uploadLimitText = ""
    @State var downloadLimitText = ""

    let onOpenVaultFolder: (String) -> Void

    public init(viewModel: TransferViewModel, onOpenVaultFolder: @escaping (String) -> Void = { _ in }) {
        self.viewModel = viewModel
        self.onOpenVaultFolder = onOpenVaultFolder
    }

    public var body: some View {
        VStack(spacing: 0) {
            if viewModel.showsSampleDataBanner {
                SampleDataBannerView()
            }
            transferContent
        }
        .vaultBackground()
    }

    private var transferContent: some View {
        Group {
            if viewModel.snapshot.batches.isEmpty {
                ContentUnavailableView {
                    Label("전송 중인 항목 없음", systemImage: "arrow.up.arrow.down")
                } description: {
                    Text("파일을 올리거나 내려받으면 여기에 진행 상황이 표시돼요.")
                }
            } else {
                transferList
            }
        }
        .navigationTitle("전송")
        .toolbar { toolbarContent }
        .task {
            syncLimitFields()
            await viewModel.refresh()
            syncLimitFields()
        }
        .confirmationDialog(
            conflictTitle,
            isPresented: $viewModel.showsConflictDialog,
            titleVisibility: .visible
        ) {
            // 자동 덮어쓰기 기본 선택을 두지 않습니다. 파괴적 동작은
            // role로 명시하고 사용자가 직접 골라야 합니다.
            Button("덮어쓰기", role: .destructive) {
                Task { await viewModel.resolveConflict(policy: .replace) }
            }
            Button("건너뛰기") {
                Task { await viewModel.resolveConflict(policy: .skip) }
            }
            Button("둘 다 유지") {
                Task { await viewModel.resolveConflict(policy: .keepBoth) }
            }
            Button("나중에 결정", role: .cancel) {
                viewModel.dismissConflictDialog()
            }
        } message: {
            Text(conflictMessage)
        }
        .alert("문제가 생겼어요", isPresented: errorPresented) {
            Button("확인") { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var conflictTitle: String {
        guard let item = viewModel.conflictItem else {
            return "이름이 같은 파일이 있어요"
        }
        return "‘\(item.name)’ 이름이 같은 파일이 있어요"
    }

    private var conflictMessage: String {
        guard let item = viewModel.conflictItem else {
            return "어떻게 처리할지 골라 주세요."
        }
        return "\(item.relativePath) 위치에 같은 이름의 파일이 이미 있어요. "
            + "덮어쓰면 기존 파일이 바뀌어요."
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.dismissError() } }
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                Task { await viewModel.retryFailed() }
            } label: {
                Label("실패 다시 시도", systemImage: "arrow.clockwise")
            }
            .accessibilityLabel("실패한 전송 모두 다시 시도")
            Button {
                Task { await viewModel.clearCompleted() }
            } label: {
                Label("완료 비우기", systemImage: "trash")
            }
            .accessibilityLabel("완료된 전송 비우기")
        }
    }

    private var transferList: some View {
        VaultList {
            summarySection
            if viewModel.conflictItem != nil {
                Section {
                    Button {
                        viewModel.presentConflictDialog()
                    } label: {
                        Label(
                            "충돌 해결이 필요한 파일이 있어요",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
                    }
                    .accessibilityLabel("충돌 해결 대화상자 열기")
                }
            }
            settingsSection
            ForEach(viewModel.snapshot.batches.reversed()) { batch in
                batchSection(batch)
            }
        }
    }
}

/// 전송 항목 한 행입니다.
struct TransferItemRow: View {
    @Bindable var viewModel: TransferViewModel
    let item: TransferItem

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.isDirectory ? "folder.fill" : item.direction.systemImage)
                .font(.title3)
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.body)
                    .lineLimit(2)
                Text(item.relativePath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if item.state == .running || item.state == .paused || item.state == .waiting {
                    ProgressView(value: item.progress)
                        .tint(CloudVaultDesignTokens.primaryAccent)
                        .accessibilityLabel("\(item.name) 진행률")
                        .accessibilityValue(
                            "\(Int((item.progress * 100).rounded()))퍼센트"
                        )
                }
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                if let errorMessage = item.errorMessage, item.state == .failed {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(CloudVaultDesignTokens.danger(for: colorScheme))
                }
            }
            Spacer(minLength: 0)
            if item.state == .asking {
                Button("해결") {
                    viewModel.presentConflictDialog()
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("\(item.name) 충돌 해결")
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            swipeButtons
        }
        .contextMenu {
            itemMenuButtons
        }
    }

    private var iconColor: Color {
        switch item.state {
        case .done:
            CloudVaultDesignTokens.success(for: colorScheme)
        case .failed, .cancelled:
            CloudVaultDesignTokens.danger(for: colorScheme)
        case .asking:
            CloudVaultDesignTokens.warning(for: colorScheme)
        case .waiting, .running, .paused, .skipped:
            CloudVaultDesignTokens.primaryAccent
        }
    }

    private var statusColor: Color {
        switch item.state {
        case .failed:
            CloudVaultDesignTokens.danger(for: colorScheme)
        case .asking:
            CloudVaultDesignTokens.warning(for: colorScheme)
        case .done:
            CloudVaultDesignTokens.success(for: colorScheme)
        case .waiting, .running, .paused, .skipped, .cancelled:
            .secondary
        }
    }

    private var statusText: String {
        let transferred = ByteCountFormatter.string(
            fromByteCount: item.transferredBytes,
            countStyle: .file
        )
        let total = ByteCountFormatter.string(
            fromByteCount: item.totalBytes,
            countStyle: .file
        )
        var text = "\(item.state.koreanTitle) · \(Int((item.progress * 100).rounded()))%"
            + " · \(transferred) / \(total)"
        if item.attemptCount > 0 {
            text += " · \(item.attemptCount)회 시도"
        }
        return text
    }

    private var accessibilityText: String {
        "\(item.direction.koreanTitle) \(item.name), \(statusText)"
    }

    @ViewBuilder
    private var swipeButtons: some View {
        switch item.state {
        case .running, .waiting:
            Button {
                Task { await viewModel.pause(itemID: item.id) }
            } label: {
                Label("일시정지", systemImage: "pause.fill")
            }
            .tint(.orange)
            Button(role: .destructive) {
                Task { await viewModel.cancel(itemID: item.id) }
            } label: {
                Label("취소", systemImage: "xmark.circle")
            }
        case .paused:
            Button {
                Task { await viewModel.resume(itemID: item.id) }
            } label: {
                Label("재개", systemImage: "play.fill")
            }
            .tint(CloudVaultDesignTokens.success(for: colorScheme))
            Button(role: .destructive) {
                Task { await viewModel.cancel(itemID: item.id) }
            } label: {
                Label("취소", systemImage: "xmark.circle")
            }
        case .failed, .cancelled:
            Button {
                Task { await viewModel.retry(itemID: item.id) }
            } label: {
                Label("재시도", systemImage: "arrow.clockwise")
            }
            .tint(CloudVaultDesignTokens.primaryAccent)
        case .asking, .done, .skipped:
            EmptyView()
        }
    }

    @ViewBuilder
    private var itemMenuButtons: some View {
        Button {
            Task { await viewModel.moveToFront(itemID: item.id) }
        } label: {
            Label("맨 앞으로 이동", systemImage: "arrow.up.to.line")
        }
        switch item.state {
        case .running, .waiting:
            Button {
                Task { await viewModel.pause(itemID: item.id) }
            } label: {
                Label("일시정지", systemImage: "pause.fill")
            }
            Button(role: .destructive) {
                Task { await viewModel.cancel(itemID: item.id) }
            } label: {
                Label("취소", systemImage: "xmark.circle")
            }
        case .paused:
            Button {
                Task { await viewModel.resume(itemID: item.id) }
            } label: {
                Label("재개", systemImage: "play.fill")
            }
            Button(role: .destructive) {
                Task { await viewModel.cancel(itemID: item.id) }
            } label: {
                Label("취소", systemImage: "xmark.circle")
            }
        case .failed, .cancelled:
            Button {
                Task { await viewModel.retry(itemID: item.id) }
            } label: {
                Label("재시도", systemImage: "arrow.clockwise")
            }
        case .asking:
            Button {
                viewModel.presentConflictDialog()
            } label: {
                Label("충돌 해결", systemImage: "exclamationmark.triangle")
            }
        case .done, .skipped:
            EmptyView()
        }
    }
}

/// 다른 탭 위에 떠 있는 미니 전송 바입니다. 탭하면 전송 탭으로 이동합니다.
public struct MiniTransferBar: View {
    public var state: TransferMiniBarState
    public var onTap: () -> Void

    public init(state: TransferMiniBarState, onTap: @escaping () -> Void) {
        self.state = state
        self.onTap = onTap
    }

    public var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(state.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text("\(Int((state.progress * 100).rounded()))%")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: state.progress)
                        .tint(CloudVaultDesignTokens.primaryAccent)
                    Text("남은 파일 \(state.remainingCount)개 · 눌러서 전송 보기")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(CloudVaultDesignTokens.raisedSurface, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "전송 진행 중, \(state.title), "
                + "\(Int((state.progress * 100).rounded()))퍼센트, "
                + "남은 파일 \(state.remainingCount)개. 전송 탭으로 이동"
        )
    }
}

extension TransferDirection {
    /// 방향 아이콘입니다.
    var systemImage: String {
        switch self {
        case .upload: "arrow.up.circle.fill"
        case .download: "arrow.down.circle.fill"
        }
    }
}

extension TransferPerfLevel {
    /// UI 표시 순서입니다. 코어 `CaseIterable` 여부를 가정하지 않습니다.
    static var allCasesForUI: [TransferPerfLevel] {
        [.normal, .fast, .max]
    }
}
