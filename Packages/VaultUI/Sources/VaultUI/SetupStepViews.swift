import SwiftUI
import VaultCore

/// 1단계: Google 로그인입니다.
struct SetupGoogleLoginStepView: View {
    @Bindable var viewModel: SetupViewModel

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(
                "사용자 본인의 Google Cloud OAuth Client ID로 Google Drive에 연결해요. "
                    + "보관함 비밀번호는 이 기기 밖으로 나가지 않아요."
            )
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            clientIDField
            statusBadges
            loginButton
        }
    }

    private var clientIDField: some View {
        VStack(alignment: .leading, spacing: 6) {
            SetupField(title: "Google OAuth Client ID") {
                TextField(
                    "예: 1234567890-….apps.googleusercontent.com",
                    text: $viewModel.clientID
                )
                .textFieldStyle(.roundedBorder)
                .setupPlainTextInput()
                .accessibilityLabel("Google OAuth Client ID 입력")
            }
            if !viewModel.clientID.isEmpty {
                Text("입력한 Client ID: \(viewModel.maskedClientID)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var statusBadges: some View {
        VStack(alignment: .leading, spacing: 8) {
            if viewModel.isDriveConnected {
                Label("Google Drive에 연결됐어요", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
            }
            if let badgeTitle = viewModel.driveLoginExpiryBadgeTitle {
                Label(
                    badgeTitle,
                    systemImage: viewModel.shouldWarnDriveLoginExpiry
                        ? "exclamationmark.triangle.fill" : "clock"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(
                    viewModel.shouldWarnDriveLoginExpiry
                        ? CloudVaultDesignTokens.warning(for: colorScheme) : Color.secondary
                )
                .accessibilityLabel("로그인 만료 상태: \(badgeTitle)")
            }
        }
    }

    @ViewBuilder
    private var loginButton: some View {
        if viewModel.isLoginInProgress {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Google 로그인을 기다리고 있어요…")
                        .font(.subheadline)
                }
                .accessibilityElement(children: .combine)
                Button(role: .destructive) {
                    viewModel.cancelLogin()
                } label: {
                    Text("로그인 취소")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("진행 중인 Google 로그인 취소")
            }
        } else {
            Button {
                viewModel.startLogin()
            } label: {
                Label(
                    viewModel.isDriveConnected ? "다시 로그인" : "Google로 로그인",
                    systemImage: "person.crop.circle.badge.checkmark"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(CloudVaultDesignTokens.onAccent)
            .controlSize(.large)
            .disabled(!viewModel.canStartLogin)
            .accessibilityLabel("Google 계정으로 로그인")
        }
    }
}

/// 2단계: 새 보관함, 기존 보관함, 복구키트 중 연결 방식을 고릅니다.
struct SetupVaultChoiceStepView: View {
    @Bindable var viewModel: SetupViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            modeCards
            modeContent
        }
    }

    private var modeCards: some View {
        VStack(spacing: 10) {
            SetupModeCard(
                title: SetupVaultMode.newVault.koreanTitle,
                description: "새 비밀번호로 암호화 보관함을 새로 만들어요.",
                systemImage: "plus.circle",
                isSelected: viewModel.state.mode == .newVault
            ) {
                viewModel.selectMode(.newVault)
            }
            SetupModeCard(
                title: SetupVaultMode.existingVault.koreanTitle,
                description: "데스크톱에서 쓰던 비밀번호로 기존 보관함에 연결해요.",
                systemImage: "lock.open",
                isSelected: viewModel.state.mode == .existingVault
            ) {
                viewModel.selectMode(.existingVault)
            }
            SetupModeCard(
                title: SetupVaultMode.recoveryKit.koreanTitle,
                description: "복구키트 텍스트를 붙여넣어 한 번에 복원해요.",
                systemImage: "doc.text.magnifyingglass",
                isSelected: viewModel.state.mode == .recoveryKit
            ) {
                viewModel.selectMode(.recoveryKit)
            }
        }
    }

    @ViewBuilder
    private var modeContent: some View {
        switch viewModel.state.mode {
        case .newVault:
            SetupPasswordFieldsView(viewModel: viewModel, showsGenerateButton: true, password2Optional: false)
        case .existingVault:
            SetupPasswordFieldsView(viewModel: viewModel, showsGenerateButton: false, password2Optional: true)
        case .recoveryKit:
            SetupRecoveryKitImportView(viewModel: viewModel)
        }
    }
}

/// 비밀번호와 보조 비밀번호 입력입니다. 평문으로 보여주지 않습니다.
struct SetupPasswordFieldsView: View {
    @Bindable var viewModel: SetupViewModel
    let showsGenerateButton: Bool
    let password2Optional: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            passwordField(
                title: "비밀번호",
                placeholder: "12자 이상 입력해 주세요",
                text: $viewModel.password,
                accessibilityLabel: "보관함 비밀번호 입력"
            )
            passwordField(
                title: "보조 비밀번호",
                placeholder: password2Optional ? "없으면 비워 두세요" : "12자 이상 입력해 주세요",
                text: $viewModel.password2,
                accessibilityLabel: "보관함 보조 비밀번호 입력"
            )
            if showsGenerateButton {
                generateButton
            }
        }
    }

    private func passwordField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        accessibilityLabel: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SetupField(title: title) {
                SecureField(placeholder, text: text)
                    .textFieldStyle(.roundedBorder)
                    .setupPlainTextInput()
                    .accessibilityLabel(accessibilityLabel)
            }
            if !text.wrappedValue.isEmpty, text.wrappedValue.count < 12 {
                Text("현재 \(text.wrappedValue.count)자예요. 12자 이상 입력해 주세요.")
                    .font(.caption)
                    .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
            }
        }
    }

    private var generateButton: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                viewModel.generatePasswords()
            } label: {
                Label("비밀번호 자동 생성", systemImage: "dice")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel("비밀번호와 보조 비밀번호 자동 생성")
            Text("자동 생성한 비밀번호는 화면에 보여주지 않아요. 다음 단계에서 복구키트로 꼭 저장해 주세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 복구키트 텍스트 붙여넣기와 불러오기 입니다.
struct SetupRecoveryKitImportView: View {
    @Bindable var viewModel: SetupViewModel

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SetupMessageBanner(
                title: "민감한 정보예요",
                message: "복구키트에는 비밀번호가 그대로 들어 있어요. 다른 사람과 공유하지 말고, 붙여넣은 뒤에는 클립보드를 비워 주세요.",
                systemImage: "exclamationmark.triangle.fill",
                color: CloudVaultDesignTokens.warning(for: colorScheme),
                onDismiss: nil
            )
            SetupField(title: "복구키트 텍스트") {
                TextEditor(text: $viewModel.recoveryKitText)
                    .font(.callout.monospaced())
                    .frame(minHeight: 140)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.35), lineWidth: 1)
                    )
                    .accessibilityLabel("복구키트 텍스트 붙여넣기")
            }
            importButton
        }
    }

    private var importButton: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await viewModel.importRecoveryKit() }
            } label: {
                Label("복구키트 불러오기", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(CloudVaultDesignTokens.onAccent)
            .controlSize(.large)
            .disabled(viewModel.recoveryKitText.isEmpty)
            .accessibilityLabel("붙여넣은 복구키트 불러오기")
            if viewModel.recoveryKitImported {
                Label("복구키트를 불러왔어요. 비밀번호가 채워졌어요.", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CloudVaultDesignTokens.success(for: colorScheme))
            }
        }
    }
}
