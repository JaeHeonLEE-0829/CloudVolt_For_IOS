import SwiftUI
import VaultCore

/// 설정 화면의 로컬 백업 스냅샷 목록과 되돌리기입니다.
extension SafetyView {
    var restorePresented: Binding<Bool> {
        Binding(
            get: { restoreTarget != nil },
            set: { if !$0 { restoreTarget = nil } }
        )
    }

    func restoreMessage(for snapshot: SafetySnapshot) -> String {
        "\(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))에 백업한 앱 잠금, 화면 설정, "
            + "즐겨찾기, 보기 설정으로 바꿔요. 켜 둔 앱 잠금은 끄지 않아요. 지금 상태는 먼저 백업해 두어서 다시 돌아올 수 있어요. "
            + "보관함의 파일은 바뀌지 않아요."
    }

    var snapshotSection: some View {
        Section {
            if viewModel.snapshots.isEmpty, !viewModel.isLoading {
                Label("아직 백업 스냅샷이 없어요.", systemImage: "archivebox")
                    .foregroundStyle(.secondary)
            }
            ForEach(viewModel.snapshots) { snapshot in
                snapshotRow(snapshot)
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
            .disabled(viewModel.isCreatingSnapshot || viewModel.isRestoringSnapshot)
        } header: {
            Text("로컬 백업 스냅샷")
        } footer: {
            Text(
                "앱 잠금과 화면 설정, 즐겨찾기, 보기 설정을 기기 안에만 백업해요. 하루에 한 번, 앱을 업데이트한 뒤 처음 켤 때, "
                    + "되돌리기 직전에 저절로 만들고 최신 14개를 보관해요. 비밀번호와 로그인 정보는 넣지 않아요."
            )
        }
    }

    private func snapshotRow(_ snapshot: SafetySnapshot) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.reason.safetyKoreanTitle)
                    .font(.headline)
                Text(
                    "\(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened)) · "
                        + byteText(snapshot.sizeBytes)
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                if !snapshot.isVerified {
                    Label("손상되어 되돌릴 수 없어요", systemImage: "exclamationmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if snapshot.isVerified {
                Button("되돌리기") { restoreTarget = snapshot }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isRestoringSnapshot || viewModel.isCreatingSnapshot)
                    .accessibilityLabel("\(snapshot.reason.safetyKoreanTitle)으로 되돌리기")
            }
        }
    }
}
