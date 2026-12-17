import SwiftUI
import UniformTypeIdentifiers
import VaultCore
#if canImport(CoreImage)
    import CoreImage
#endif

/// 3단계: 복구키트 저장 확인입니다.
struct SetupRecoveryKitSaveStepView: View {
    @Bindable var viewModel: SetupViewModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var showsExporter = false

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
            RecoveryKitQRCodeView(payload: viewModel.recoveryKitExportText)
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
            .foregroundStyle(CloudVaultDesignTokens.onAccent)
            .controlSize(.large)
            .accessibilityLabel("복구키트 공유 또는 파일로 저장하기")
            .accessibilityHint("비밀번호가 들어 있는 민감한 텍스트를 공유합니다")
            Button {
                showsExporter = true
            } label: {
                Label("파일로 저장하기", systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityLabel("복구키트를 파일로 저장하기")
            .fileExporter(
                isPresented: $showsExporter,
                document: RecoveryKitDocument(text: viewModel.recoveryKitExportText),
                contentType: .plainText,
                defaultFilename: "CloudVault-복구키트.txt"
            ) { result in
                switch result {
                case .success:
                    Task { await viewModel.saveRecoveryKit() }
                case let .failure(error):
                    viewModel.presentError(error)
                }
            }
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

/// 시스템 저장 창에 넘기는 복구키트 파일입니다.
private struct RecoveryKitDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        text = String(bytes: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? ""
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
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
                .foregroundStyle(CloudVaultDesignTokens.onAccent)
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

/// 복구키트 QR 코드 표시입니다.
///
/// QR 페이로드는 복구키트 텍스트 그대로라 비밀번호가 평문으로
/// 들어갑니다. 사용자가 명시적으로 열 때만 생성해 보여주고,
/// 다른 기기로 오프라인 스캔해 보관할 수 있게 합니다.
struct RecoveryKitQRCodeView: View {
    let payload: String

    @State private var qrImage: CGImage?
    @State private var showsQRCode = false
    @State private var generationFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsQRCode, let qrImage {
                Image(decorative: qrImage, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 260)
                    .padding(12)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("복구키트 QR 코드")
                    .accessibilityHint("비밀번호가 들어 있으니 다른 사람이 스캔하지 못하게 하세요")
                Text("이 QR 코드에는 비밀번호가 그대로 들어 있어요. 안전한 곳에서만 스캔해 보관하세요.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    showsQRCode = false
                    self.qrImage = nil
                } label: {
                    Label("QR 코드 숨기기", systemImage: "eye.slash")
                }
            } else {
                Button {
                    generateQRCode()
                } label: {
                    Label("QR 코드로 보기", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityLabel("복구키트 QR 코드 보기")
                .accessibilityHint("비밀번호가 들어 있는 QR 코드를 화면에 표시합니다")
                if generationFailed {
                    Text("QR 코드를 만들 수 없어요. 파일로 저장해 주세요.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: payload) {
            // 비밀번호가 바뀌면 이전 QR을 화면에서 지웁니다.
            showsQRCode = false
            qrImage = nil
            generationFailed = false
        }
    }

    private func generateQRCode() {
        #if canImport(CoreImage)
            let data = Data(payload.utf8)
            // 오류 정정 수준 M 기준 실제 용량보다 보수적인 상한입니다.
            guard data.count <= 2_000,
                  let filter = CIFilter(name: "CIQRCodeGenerator")
            else {
                generationFailed = true
                return
            }
            filter.setValue(data, forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            guard let output = filter.outputImage else {
                generationFailed = true
                return
            }
            let scaled = output.transformed(
                by: CGAffineTransform(scaleX: 8, y: 8)
            )
            guard let image = CIContext().createCGImage(
                scaled,
                from: scaled.extent
            ) else {
                generationFailed = true
                return
            }
            qrImage = image
            generationFailed = false
            showsQRCode = true
        #else
            generationFailed = true
        #endif
    }
}
