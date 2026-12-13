import SwiftUI
import VaultCore

/// 4단계 초기 설정 온보딩 화면입니다.
///
/// 1) Google 로그인 2) 새 보관함/기존 보관함/복구키트 선택
/// 3) 복구키트 저장 확인 4) MEGA 선택 연결 순서로 진행합니다.
/// iPhone과 iPad 모두에서 최대 너비를 제한해 가운데 정렬하고,
/// Dynamic Type 글자 크기를 그대로 존중합니다.
public struct SetupView: View {
    @State private var viewModel: SetupViewModel
    private let onCompleted: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    public init(
        viewModel: SetupViewModel = SetupViewModel(),
        onCompleted: (() -> Void)? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.onCompleted = onCompleted
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    headerView
                    progressView
                    stepContentView
                    messageView
                    navigationView
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("초기 설정")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .tint(brandColor)
        .onChange(of: viewModel.isCompleted) { _, completed in
            if completed {
                // 보관함 비밀번호를 공유 Keychain에 먼저 저장해야
                // File Provider가 보관함을 열 수 있습니다.
                Task { await viewModel.persistVaultPasswordsIfNeeded() }
            }
        }
        .onChange(of: viewModel.vaultPasswordsSaved) { _, saved in
            if saved {
                onCompleted?()
            }
        }
    }

    private var brandColor: Color {
        CloudVaultDesignTokens.primaryAccent(for: colorScheme)
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.largeTitle)
                .foregroundStyle(brandColor)
                .accessibilityHidden(true)
            Text("CloudVault 초기 설정")
                .font(.title2.bold())
            Text("암호화 보관함을 이 기기에 안전하게 연결해요.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var progressView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(0 ..< 4, id: \.self) { index in
                    Capsule()
                        .fill(index < viewModel.currentStepNumber ? brandColor : Color.secondary.opacity(0.25))
                        .frame(height: 6)
                }
            }
            Text("\(viewModel.currentStepNumber)/4단계 · \(viewModel.state.step.koreanTitle)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("설정 진행 단계")
        .accessibilityValue("4단계 중 \(viewModel.currentStepNumber)단계, \(viewModel.state.step.koreanTitle)")
    }

    @ViewBuilder
    private var stepContentView: some View {
        switch viewModel.state.step {
        case .googleLogin:
            SetupGoogleLoginStepView(viewModel: viewModel)
        case .vaultChoice:
            SetupVaultChoiceStepView(viewModel: viewModel)
        case .recoveryKitSave:
            SetupRecoveryKitSaveStepView(viewModel: viewModel)
        case .megaOptional:
            SetupMegaStepView(viewModel: viewModel)
        case .completed:
            SetupCompletedView(viewModel: viewModel)
        }
    }

    @ViewBuilder
    private var messageView: some View {
        if let errorMessage = viewModel.errorMessage {
            SetupMessageBanner(
                title: nil,
                message: errorMessage,
                systemImage: "exclamationmark.octagon.fill",
                color: CloudVaultDesignTokens.danger(for: colorScheme),
                onDismiss: { viewModel.dismissError() }
            )
        } else if let validationMessage = viewModel.visibleValidationMessage {
            SetupMessageBanner(
                title: nil,
                message: validationMessage,
                systemImage: "exclamationmark.triangle.fill",
                color: CloudVaultDesignTokens.warning(for: colorScheme),
                onDismiss: nil
            )
        }
    }

    @ViewBuilder
    private var navigationView: some View {
        if !viewModel.isCompleted {
            HStack(spacing: 12) {
                if viewModel.canGoBack {
                    Button("이전") {
                        viewModel.goBack()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel("이전 단계로 돌아가기")
                }
                Spacer(minLength: 0)
                Button(viewModel.nextButtonTitle) {
                    viewModel.advance()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityLabel("\(viewModel.nextButtonTitle) 단계로 이동")
                .accessibilityHint(
                    viewModel.canProceed ? "다음 단계로 넘어갑니다" : "아직 필요한 입력이 남아 있어요"
                )
            }
        }
    }
}

#Preview("초기 설정") {
    SetupView(viewModel: .preview)
}
