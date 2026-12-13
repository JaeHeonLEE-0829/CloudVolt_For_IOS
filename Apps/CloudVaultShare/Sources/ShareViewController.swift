import UIKit
import UniformTypeIdentifiers
import VaultCore
import VaultCrypto

/// 공유 시트에서 받은 항목을 보관함 업로드 큐에 적재하는 익스텐션입니다.
///
/// 파일·이미지·동영상은 먼저 App Group 컨테이너로 파일 복사해 크기를
/// 확인한 뒤, 코어 `ShareUploadQueue(directory:)`에 적재합니다.
/// 큐 경계가 `Data` 단위라 항목당 크기 상한을 두고, 초과하면 한국어
/// 오류로 거절합니다. 실제 암호화 업로드는 메인 앱이 큐를 인계받아
/// 수행합니다. 이 타깃은 Tier 1만 링크하며 `VLCKit`/`librclone`을
/// 포함하지 않습니다.
@MainActor
final class ShareViewController: UIViewController {
    /// 항목당 크기 상한입니다. 초과하면 한국어 오류로 거절합니다.
    nonisolated static let maximumItemBytes: Int64 = 64 * 1_024 * 1_024
    /// 마지막 업로드 폴더를 기억하는 App Group 기본값 키입니다.
    private static let lastFolderDefaultsKey = "share.lastUploadFolderPath"

    private let summaryLabel = UILabel()
    private let folderLabel = UILabel()
    private let folderTextField = UITextField()
    private let statusLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let uploadButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    private var attachments: [NSItemProvider] = []
    private var isUploading = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "CloudVault에 올리기"
        attachments = collectAttachments()
        buildInterface()
        updateSummary()
    }

    // MARK: - 화면 구성

    private func buildInterface() {
        summaryLabel.numberOfLines = 0
        summaryLabel.textAlignment = .center
        summaryLabel.font = .preferredFont(forTextStyle: .headline)
        summaryLabel.adjustsFontForContentSizeCategory = true

        folderLabel.text = "올릴 폴더 경로"
        folderLabel.font = .preferredFont(forTextStyle: .subheadline)
        folderLabel.adjustsFontForContentSizeCategory = true

        folderTextField.placeholder = "/ (보관함 루트)"
        folderTextField.text = lastUploadFolderPath()
        folderTextField.borderStyle = .roundedRect
        folderTextField.autocorrectionType = .no
        folderTextField.autocapitalizationType = .none
        folderTextField.accessibilityLabel = "올릴 폴더 경로"
        folderTextField.accessibilityHint = "비워 두면 보관함 루트에 올려요."

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel

        activityIndicator.hidesWhenStopped = true

        uploadButton.setTitle("보관함에 올리기", for: .normal)
        uploadButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        uploadButton.addTarget(self, action: #selector(uploadTapped), for: .touchUpInside)
        uploadButton.accessibilityLabel = "보관함에 올리기"

        cancelButton.setTitle("취소", for: .normal)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.accessibilityLabel = "취소"

        let buttonStack = UIStackView(arrangedSubviews: [cancelButton, uploadButton])
        buttonStack.axis = .horizontal
        buttonStack.distribution = .fillEqually
        buttonStack.spacing = 16

        let stack = UIStackView(arrangedSubviews: [
            summaryLabel,
            folderLabel,
            folderTextField,
            activityIndicator,
            statusLabel,
            buttonStack,
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        activateLayoutConstraints(stack: stack)
    }

    private func activateLayoutConstraints(stack: UIStackView) {
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor,
                constant: 24
            ),
            stack.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: 24
            ),
            stack.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -24
            ),
            activityIndicator.centerXAnchor.constraint(equalTo: stack.centerXAnchor),
        ])
    }

    private func updateSummary() {
        if attachments.isEmpty {
            summaryLabel.text = "공유한 항목을 찾지 못했어요."
            uploadButton.isEnabled = false
        } else {
            summaryLabel.text = "공유한 항목 \(attachments.count)개를 보관함에 올릴 준비가 됐어요."
            uploadButton.isEnabled = true
        }
    }

    // MARK: - 입력 수집

    private func collectAttachments() -> [NSItemProvider] {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        return items.flatMap { $0.attachments ?? [] }
    }

    private func lastUploadFolderPath() -> String {
        let defaults = UserDefaults(suiteName: VaultCoreModule.appGroupIdentifier)
        return defaults?.string(forKey: Self.lastFolderDefaultsKey) ?? "/"
    }

    private func rememberUploadFolderPath(_ path: String) {
        let defaults = UserDefaults(suiteName: VaultCoreModule.appGroupIdentifier)
        defaults?.set(path, forKey: Self.lastFolderDefaultsKey)
    }

    /// 폴더 경로를 NFC 정규화하고 `/`로 시작하게 맞춥니다. 비면 루트입니다.
    private func normalizedFolderPath(_ rawValue: String?) -> String {
        let trimmed = (rawValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        let segments = trimmed.split(separator: "/").map(String.init)
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return segments.isEmpty ? "/" : "/" + segments.joined(separator: "/")
    }

    // MARK: - 동작

    @objc private func cancelTapped() {
        guard !isUploading else { return }
        let error = NSError(
            domain: "local.cloudvault.share",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "공유를 취소했어요."]
        )
        extensionContext?.cancelRequest(withError: error)
    }

    @objc private func uploadTapped() {
        guard !isUploading else { return }
        isUploading = true
        uploadButton.isEnabled = false
        cancelButton.isEnabled = false
        activityIndicator.startAnimating()
        statusLabel.text = "보관함 업로드 큐에 넣고 있어요."
        Task {
            await performUpload()
        }
    }

    private func performUpload() async {
        defer {
            isUploading = false
            activityIndicator.stopAnimating()
            cancelButton.isEnabled = true
            uploadButton.isEnabled = !attachments.isEmpty
        }
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: VaultCoreModule.appGroupIdentifier
        ) else {
            statusLabel.text = "공유 저장 공간을 열지 못했어요. CloudVault 앱을 먼저 실행해 주세요."
            return
        }
        let queueDirectory = containerURL
            .appendingPathComponent("ShareUploadQueue", isDirectory: true)
        let stagingDirectory = queueDirectory
            .appendingPathComponent("incoming", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: stagingDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            statusLabel.text = "업로드 준비 폴더를 만들지 못했어요. 다시 시도해 주세요."
            return
        }

        let folderPath = normalizedFolderPath(folderTextField.text)
        let queue = ShareUploadQueue(directory: queueDirectory)
        let result = await enqueueAttachments(
            queue: queue,
            stagingDirectory: stagingDirectory,
            folderPath: folderPath
        )
        let enqueuedCount = result.count
        let failureMessage = result.failureMessage

        reportUploadResult(
            enqueuedCount: enqueuedCount,
            folderPath: folderPath,
            failureMessage: failureMessage
        )
    }

    private func enqueueAttachments(
        queue: ShareUploadQueue,
        stagingDirectory: URL,
        folderPath: String
    ) async -> (count: Int, failureMessage: String?) {
        var enqueuedCount = 0
        var failureMessage: String?
        for provider in attachments {
            do {
                let staged = try await stageAttachment(provider, into: stagingDirectory)
                _ = try queue.enqueue(
                    fileName: staged.fileName,
                    data: staged.data,
                    targetFolderPath: folderPath,
                    now: Date()
                )
                enqueuedCount += 1
            } catch let error as ShareStagingError {
                failureMessage = error.koreanMessage
            } catch {
                failureMessage = "일부 항목을 업로드 큐에 넣지 못했어요."
            }
        }
        return (enqueuedCount, failureMessage)
    }

    private func reportUploadResult(
        enqueuedCount: Int,
        folderPath: String,
        failureMessage: String?
    ) {
        if enqueuedCount > 0 {
            rememberUploadFolderPath(folderPath)
        }
        if enqueuedCount == attachments.count {
            statusLabel.text = "항목 \(enqueuedCount)개를 업로드 큐에 넣었어요. CloudVault 앱에서 업로드가 이어져요."
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        } else if enqueuedCount > 0 {
            statusLabel.text = "항목 \(enqueuedCount)개를 넣었지만 일부는 실패했어요. "
                + (failureMessage ?? "")
        } else {
            statusLabel.text = failureMessage ?? "업로드 큐에 넣지 못했어요. 다시 시도해 주세요."
        }
    }

    // MARK: - 항목 스테이징(파일 복사 경계)
}
