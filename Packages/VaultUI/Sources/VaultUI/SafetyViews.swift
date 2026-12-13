import SwiftUI
import VaultCore

/// 안전장치 화면입니다.
///
/// 백업 스냅샷, 마스킹 진단 리포트, Google 구독 알림, 전체 복호화 백업,
/// Face ID 잠금과 화면 설정을 한곳에서 다룹니다. 기본 생성자는 목 데이터로
/// 동작하고, 실연동은 코디네이터가 액션을 채운 뷰 모델을 주입합니다.
/// 더보기 탭(`VaultMoreView`)을 건드리지 않도록 앱 루트에서 별도 탭/시트로
/// 연결하는 것을 전제합니다.
public struct SafetyView: View {
    @Bindable var viewModel: SafetyViewModel
    @Environment(\.colorScheme) private var colorScheme

    public init(viewModel: SafetyViewModel) {
        self.viewModel = viewModel
    }

    public init() {
        viewModel = SafetyViewModel()
    }

    public var body: some View {
        List {
            if let statusMessage = viewModel.statusMessage {
                Section {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
                        .accessibilityLabel(statusMessage)
                }
            }
            subscriptionSection
            snapshotSection
            diagnosticSection
            decryptedBackupSection
            lockSection
            appearanceSection
        }
        .navigationTitle("안전장치")
        .tint(CloudVaultDesignTokens.primaryAccent(for: colorScheme))
        .task {
            await viewModel.load()
        }
        .refreshable {
            await viewModel.load()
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

    // MARK: - 구독 알림

    private var subscriptionSection: some View {
        Section("Google 저장 용량 구독") {
            if viewModel.isLoading, viewModel.snapshots.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("구독 상태를 확인하고 있어요.")
                        .foregroundStyle(.secondary)
                }
            }
            if viewModel.subscriptionStatus.alert != .none {
                let alert = viewModel.subscriptionStatus.alert
                Label(alert.safetyKoreanTitle, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
                    .font(.headline)
                Text(alert.safetyKoreanMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Label("구독 상태가 정상이에요.", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
            }
            if let endsAt = viewModel.subscriptionStatus.endsAt {
                LabeledContent(
                    "종료일",
                    value: endsAt.formatted(date: .abbreviated, time: .omitted)
                )
            }
            if viewModel.subscriptionStatus.totalBytes > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: viewModel.subscriptionStatus.usageFraction)
                        .accessibilityLabel("저장 용량 사용률")
                        .accessibilityValue(
                            "\(Int((viewModel.subscriptionStatus.usageFraction * 100).rounded()))퍼센트"
                        )
                    Text(
                        "\(byteText(viewModel.subscriptionStatus.usedBytes)) / "
                            + byteText(viewModel.subscriptionStatus.totalBytes)
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - 백업 스냅샷

    private var snapshotSection: some View {
        Section {
            if viewModel.snapshots.isEmpty, !viewModel.isLoading {
                Label("아직 백업 스냅샷이 없어요.", systemImage: "archivebox")
                    .foregroundStyle(.secondary)
            }
            ForEach(viewModel.snapshots) { snapshot in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(snapshot.reason.safetyKoreanTitle)
                            .font(.headline)
                        Spacer()
                        if snapshot.isVerified {
                            Label("검증 완료", systemImage: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
                        } else {
                            Label("검증 필요", systemImage: "exclamationmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
                        }
                    }
                    Text(
                        "\(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened)) · "
                            + "파일 \(snapshot.fileCount)개 · \(byteText(snapshot.sizeBytes))"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Button {
                Task { await viewModel.createSnapshot() }
            } label: {
                if viewModel.isCreatingSnapshot {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("스냅샷을 만들고 있어요.")
                    }
                } else {
                    Label("지금 백업 스냅샷 만들기", systemImage: "plus.circle.fill")
                }
            }
            .disabled(viewModel.isCreatingSnapshot)
        } header: {
            Text("로컬 백업 스냅샷")
        } footer: {
            Text("설정·즐겨찾기·전송 큐 같은 핵심 상태를 기기 안에만 백업해요. 최신 14개까지 보관합니다.")
        }
    }

    // MARK: - 진단 리포트

    private var diagnosticSection: some View {
        Section {
            if let report = viewModel.diagnosticReportText, !report.isEmpty {
                Text(report)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .accessibilityLabel("마스킹된 진단 리포트 미리보기")
                ShareLink(item: report) {
                    Label("진단 리포트 공유", systemImage: "square.and.arrow.up")
                }
                Button {
                    Task { await viewModel.shareDiagnosticReport() }
                } label: {
                    Label("공유 경계로 보내기", systemImage: "paperplane")
                }
            }
            Button {
                Task { await viewModel.loadDiagnosticReport() }
            } label: {
                if viewModel.isLoadingDiagnosticReport {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("진단 리포트를 만들고 있어요.")
                    }
                } else {
                    Label(
                        viewModel.diagnosticReportText == nil
                            ? "진단 리포트 미리보기"
                            : "진단 리포트 다시 만들기",
                        systemImage: "stethoscope"
                    )
                }
            }
            .disabled(viewModel.isLoadingDiagnosticReport)
        } header: {
            Text("문제 해결 · 진단 리포트")
        } footer: {
            Text("비밀번호·토큰·Drive ID·암호화 파일명은 자동으로 가려진 상태로만 공유돼요.")
        }
    }

    // MARK: - 전체 복호화 백업

    private var decryptedBackupSection: some View {
        Section {
            if let plan = viewModel.decryptedBackupPlan {
                LabeledContent("백업할 항목", value: "\(plan.itemCount)개")
                LabeledContent("전체 용량", value: byteText(plan.totalBytes))
                LabeledContent("백업 대상", value: plan.destinationDescription)
                Button {
                    Task { await viewModel.startDecryptedBackup() }
                } label: {
                    if viewModel.isStartingDecryptedBackup {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("복호화 백업을 시작하고 있어요.")
                        }
                    } else {
                        Label("전체 복호화 백업 시작", systemImage: "externaldrive.fill.badge.checkmark")
                    }
                }
                .disabled(viewModel.isStartingDecryptedBackup || plan.isEmpty)
            } else {
                Button {
                    Task { await viewModel.loadDecryptedBackupPlan() }
                } label: {
                    Label("복호화 백업 계획 확인", systemImage: "list.bullet.clipboard")
                }
            }
        } header: {
            Text("보관함 전체 복호화 백업")
        } footer: {
            Text("구독 종료나 용량 축소에 대비해 보관함 전체를 복호화해 로컬·외장 저장소에 복사해요.")
        }
    }

    // MARK: - 앱 잠금
}
