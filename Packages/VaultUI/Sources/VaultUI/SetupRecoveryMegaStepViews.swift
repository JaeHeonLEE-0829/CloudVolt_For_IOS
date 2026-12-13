import SwiftUI
import VaultCore

/// 3단계: 복구키트 저장 확인입니다.
struct SetupRecoveryKitSaveStepView: View {
    @Bindable var viewModel: SetupViewModel

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SetupMessageBanner(
                title: "복구키트를 Google Drive에 올리지 마세요",
                message: "복구키트에는 비밀번호가 그대로 들어 있어요. Drive에 올리면 암호화가 무의미해져요. "
                    + "이 기기 밖의 안전한 곳에만 저장해 주세요.",
                systemImage: "exclamationmark.triangle.fill",
                color: CloudVaultDesignTokens.danger(for: colorScheme),
                onDismiss: nil
            )
            Text(
                "비밀번호를 잊으면 복구키트 없이는 보관함을 열 수 없어요. "
                    + "CloudVault-복구키트.txt를 안전한 곳에 저장한 뒤 아래 확인을 눌러 주세요."
            )
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            saveButtons
            savedToggle
        }
    }

    private var saveButtons: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShareLink(item: viewModel.recoveryKitExportText) {
                Label("복구키트 공유·저장하기", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityLabel("복구키트 공유 또는 파일로 저장하기")
            .accessibilityHint("비밀번호가 들어 있는 민감한 텍스트를 공유합니다")
            Button {
                Task { await viewModel.saveRecoveryKit() }
            } label: {
                Label("파일로 저장하기", systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel("복구키트를 파일로 저장하기")
        }
    }

    private var savedToggle: some View {
        Toggle(isOn: $viewModel.recoveryKitSaved) {
            Text("복구키트를 안전한 곳에 저장했어요")
                .font(.body.weight(.semibold))
        }
        .accessibilityLabel("복구키트 저장 완료 확인")
        .accessibilityHint("저장을 마쳤을 때만 켜 주세요")
    }
}

/// 4단계: 선택 사항인 MEGA 연결입니다. 건너뛸 수 있습니다.
struct SetupMegaStepView: View {
    @Bindable var viewModel: SetupViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("MEGA에서 파일을 옮겨올 때만 필요해요. 지금 연결하지 않아도 나중에 설정에서 연결할 수 있어요.")
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: $viewModel.wantsMega) {
                Text("MEGA 계정 연결하기")
                    .font(.body.weight(.semibold))
            }
            .accessibilityLabel("MEGA 계정 연결 여부")
            if viewModel.wantsMega {
                megaFields
            }
            skipButton
        }
    }

    private var megaFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            SetupField(title: "MEGA 이메일") {
                TextField("예: name@example.com", text: $viewModel.megaEmail)
                    .textFieldStyle(.roundedBorder)
                    .setupEmailInput()
                    .accessibilityLabel("MEGA 이메일 입력")
            }
            SetupField(title: "2단계 인증 코드") {
                TextField("인증 앱의 6자리 코드", text: $viewModel.megaTwoFactorCode)
                    .textFieldStyle(.roundedBorder)
                    .setupOneTimeCodeInput()
                    .accessibilityLabel("MEGA 2단계 인증 코드 입력")
            }
            connectButton
            Text("연결 정보는 이 기기의 Keychain에만 저장돼요.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var connectButton: some View {
        Button {
            Task { await viewModel.connectMega() }
        } label: {
            Label("MEGA 연결하기", systemImage: "link")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(viewModel.megaEmail.isEmpty)
        .accessibilityLabel("입력한 정보로 MEGA 연결하기")
    }

    private var skipButton: some View {
        Button {
            viewModel.skipMega()
        } label: {
            Text("건너뛰기")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityLabel("MEGA 연결 건너뛰고 설정 마치기")
    }
}

/// 설정 완료 화면입니다. 보관함 탐색기는 이후 마일스톤에서 연결합니다.
struct SetupCompletedView: View {
    @Bindable var viewModel: SetupViewModel

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.largeTitle)
                .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
                .accessibilityHidden(true)
            Text("설정이 완료됐어요")
                .font(.title3.bold())
            Text("복구키트를 안전한 곳에 보관했는지 한 번 더 확인해 주세요.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if viewModel.isSavingVaultPasswords {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("보관함 비밀번호를 안전하게 저장하고 있어요.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if !viewModel.vaultPasswordsSaved {
                Button {
                    Task { await viewModel.persistVaultPasswordsIfNeeded() }
                } label: {
                    Text("비밀번호 저장 다시 시도")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel("보관함 비밀번호 저장 다시 시도")
            }
            Button {
                viewModel.reset()
            } label: {
                Text("처음부터 다시 보기")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel("초기 설정을 처음부터 다시 보기")
        }
    }
}
