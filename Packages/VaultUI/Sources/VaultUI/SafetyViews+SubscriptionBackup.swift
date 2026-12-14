import SwiftUI
import VaultCore

/// 구독 알림과 전체 복호화 백업 섹션입니다.
extension SafetyView {
    // MARK: - 구독 알림

    var subscriptionSection: some View {
        Section {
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
                if let snoozedUntil = viewModel.subscriptionStatus.snoozedUntil {
                    Label(
                        "\(snoozedUntil.formatted(date: .abbreviated, time: .shortened))에 다시 알려드려요.",
                        systemImage: "bell.badge"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                } else {
                    Button {
                        Task { await viewModel.snoozeSubscriptionAlert() }
                    } label: {
                        Label("내일 다시 알림", systemImage: "bell.slash")
                    }
                    .disabled(viewModel.isSnoozingSubscriptionAlert)
                }
            } else {
                Label("구독 상태가 정상이에요.", systemImage: "checkmark.shield.fill")
                    .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
            }
            SubscriptionExpiryDateEditor(viewModel: viewModel)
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
        } header: {
            Text("Google 저장 용량 구독")
        } footer: {
            Text(
                "Google One 종료일은 Google Drive에서 자동으로 가져올 수 없어요. "
                    + "직접 입력하면 종료 7일 전과 종료일 아침에 알려드려요."
            )
        }
    }

    // MARK: - 전체 복호화 백업

    var decryptedBackupSection: some View {
        Section {
            if let plan = viewModel.decryptedBackupPlan {
                LabeledContent("백업할 항목", value: "\(plan.itemCount)개")
                LabeledContent("전체 용량", value: byteText(plan.totalBytes))
                LabeledContent("백업 대상", value: plan.destinationDescription)
                Picker(selection: backupConflictPolicyBinding) {
                    ForEach(TransferConflictPolicy.allCases, id: \.self) { policy in
                        Text(policy.koreanTitle).tag(policy)
                    }
                } label: {
                    Label("같은 이름이 있으면", systemImage: "doc.on.doc")
                }
                .disabled(viewModel.isStartingDecryptedBackup)
                if viewModel.isStartingDecryptedBackup, let progress = viewModel.decryptedBackupProgress {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress.fraction)
                            .accessibilityLabel("복호화 백업 진행률")
                            .accessibilityValue(
                                "\(Int((progress.fraction * 100).rounded()))퍼센트"
                            )
                        Text(
                            "파일 \(progress.completedFileCount)/\(progress.totalFileCount)개 · "
                                + "\(byteText(progress.completedBytes)) / "
                                + byteText(progress.totalBytes)
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let currentPath = progress.currentRelativePath {
                            Text(currentPath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Button(role: .destructive) {
                        Task { await viewModel.cancelDecryptedBackup() }
                    } label: {
                        Label("백업 취소", systemImage: "stop.circle")
                    }
                }
                if let result = viewModel.decryptedBackupResult, !viewModel.isStartingDecryptedBackup {
                    Label(
                        result.koreanSummary,
                        systemImage: result.failureCount == 0 && !result.wasCancelled
                            ? "checkmark.circle.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .font(.subheadline)
                }
                Button {
                    Task { await viewModel.startDecryptedBackup() }
                } label: {
                    if viewModel.isStartingDecryptedBackup {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("복호화 백업 중이에요.")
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

    var backupConflictPolicyBinding: Binding<TransferConflictPolicy> {
        Binding(
            get: { viewModel.decryptedBackupConflictPolicy },
            set: { viewModel.setDecryptedBackupConflictPolicy($0) }
        )
    }
}

/// Google One 종료일 입력·변경·삭제 편집기입니다.
///
/// 종료일은 Drive API가 알려 주지 않아 사용자가 직접 입력합니다.
/// 저장하면 구독 알림 평가가 다시 실행돼 종료 7일 전·종료일
/// 알림이 예약되고, 삭제하면 관련 예약이 해제됩니다.
struct SubscriptionExpiryDateEditor: View {
    @Bindable var viewModel: SafetyViewModel
    @State private var isEditing = false
    @State private var draftDate = Date()
    @State private var showsDeleteConfirmation = false

    var body: some View {
        if isEditing {
            DatePicker(
                "구독 종료일",
                selection: $draftDate,
                displayedComponents: .date
            )
            .accessibilityLabel("Google One 구독 종료일 선택")
            HStack {
                Button {
                    isEditing = false
                    Task {
                        await viewModel.saveSubscriptionExpiryDate(
                            Calendar.current.startOfDay(for: draftDate)
                        )
                    }
                } label: {
                    Label("종료일 저장", systemImage: "checkmark.circle")
                }
                .disabled(viewModel.isSavingSubscriptionExpiryDate)
                Spacer()
                Button("취소", role: .cancel) {
                    isEditing = false
                }
                .disabled(viewModel.isSavingSubscriptionExpiryDate)
            }
        } else if let endsAt = viewModel.subscriptionStatus.endsAt {
            LabeledContent(
                "종료일",
                value: endsAt.formatted(date: .abbreviated, time: .omitted)
            )
            Button {
                draftDate = endsAt
                isEditing = true
            } label: {
                Label("종료일 바꾸기", systemImage: "calendar.badge.clock")
            }
            .disabled(viewModel.isSavingSubscriptionExpiryDate)
            Button(role: .destructive) {
                showsDeleteConfirmation = true
            } label: {
                Label("종료일 삭제", systemImage: "calendar.badge.minus")
            }
            .disabled(viewModel.isSavingSubscriptionExpiryDate)
            .confirmationDialog(
                "구독 종료일을 지울까요?",
                isPresented: $showsDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("종료일 삭제", role: .destructive) {
                    Task { await viewModel.saveSubscriptionExpiryDate(nil) }
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text("종료 7일 전과 종료일 알림이 해제돼요. 용량 초과·축소 알림은 그대로 유지돼요.")
            }
        } else {
            LabeledContent("종료일", value: "입력되지 않음")
            Button {
                draftDate = Calendar.current.date(
                    byAdding: .day,
                    value: 30,
                    to: Date()
                ) ?? Date()
                isEditing = true
            } label: {
                Label("종료일 입력하기", systemImage: "calendar.badge.plus")
            }
            .disabled(viewModel.isSavingSubscriptionExpiryDate)
        }
        if viewModel.isSavingSubscriptionExpiryDate {
            HStack(spacing: 12) {
                ProgressView()
                Text("종료일을 저장하고 있어요.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
