// swiftlint:disable function_body_length
import UIKit
import UniformTypeIdentifiers
import VaultCore

/// 공유 시트에서 받은 항목을 그 자리에서 보관함에 올리는 익스텐션입니다.
///
/// 받을 폴더는 폴더 피커(`ShareFolderPickerViewController`)로 고릅니다.
/// 받은 파일은 메모리에 올리지 않고 App Group 컨테이너의 `ShareUploadQueue`에 먼저
/// 넣은 뒤 `ShareDirectUploader`로 올립니다. 올리지 못한 항목은 큐에 남아 메인 앱이
/// 이어서 올립니다. 이 타깃은 Tier 1만 링크하며 `VLCKit`/`librclone`을
/// 포함하지 않습니다.
@MainActor
final class ShareViewController: UIViewController {
    private let summaryLabel = UILabel()
    private let folderLabel = UILabel()
    private let folderButton = UIButton(type: .system)
    private let authHintLabel = UILabel()
    private let statusLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let uploadButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    private var attachments: [NSItemProvider] = []
    private var isUploading = false
    /// 큐에 넣었지만 아직 올리지 않은 항목입니다.
    private var queued: [SharedItemRecord] = []
    private var uploadTask: Task<ShareDirectUploader.Result, Never>?
    private var isCancelled = false
    private var hasSavedLink = false
    /// 비밀번호로 키를 만드는 데 시간이 걸려 화면이 뜰 때 미리 준비합니다. 연결 정보가 없으면 `nil`입니다.
    private let providerTask = Task.detached { FileProviderProviderFactory.makeProvider() }
    /// 선택된 업로드 대상 폴더 경로입니다(`/`는 보관함 루트).
    private var selectedFolderPath = ShareFolderCatalog.lastUploadFolderPath()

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

        folderLabel.text = "올릴 폴더"
        folderLabel.font = .preferredFont(forTextStyle: .subheadline)
        folderLabel.adjustsFontForContentSizeCategory = true

        var folderConfiguration = UIButton.Configuration.bordered()
        folderConfiguration.image = UIImage(systemName: "folder")
        folderConfiguration.imagePadding = 8
        folderConfiguration.titleAlignment = .leading
        folderButton.configuration = folderConfiguration
        folderButton.contentHorizontalAlignment = .leading
        folderButton.addTarget(self, action: #selector(folderTapped), for: .touchUpInside)
        folderButton.accessibilityHint = "공유한 항목을 받을 보관함 폴더를 골라요."
        updateFolderButton()

        authHintLabel.numberOfLines = 0
        authHintLabel.textAlignment = .center
        authHintLabel.font = .preferredFont(forTextStyle: .footnote)
        authHintLabel.adjustsFontForContentSizeCategory = true
        authHintLabel.textColor = .secondaryLabel
        authHintLabel.isHidden = true
        Task {
            guard await providerTask.value == nil else { return }
            authHintLabel.text = ShareFolderCatalog.publishedAuthState() == true
                ? "CloudVault 앱을 한 번 열면 다음부터 여기서 바로 올릴 수 있어요."
                : "CloudVault 앱에서 로그인과 보관함 열기를 마친 뒤 업로드가 이어져요."
            authHintLabel.isHidden = false
        }

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel

        activityIndicator.hidesWhenStopped = true
        progressView.isHidden = true
        progressView.accessibilityLabel = "올리기 진행률"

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
            folderButton,
            authHintLabel,
            activityIndicator,
            progressView,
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
        let providers = items.flatMap { $0.attachments ?? [] }
        // 브라우저는 이미지와 함께 그 페이지 주소도 보냅니다. 파일이 있으면 주소는 올리지 않습니다.
        let files = providers.filter { !Self.isLinkOnly($0) }
        return files.contains(where: Self.isFile) ? files : providers
    }

    private func updateFolderButton() {
        let displayName = ShareFolderCatalog.displayName(forFolderPath: selectedFolderPath)
        folderButton.configuration?.title = displayName
        folderButton.accessibilityLabel = "올릴 폴더: \(displayName)"
    }

    @objc private func folderTapped() {
        guard !isUploading else { return }
        let picker = ShareFolderPickerViewController(selectedFolderPath: selectedFolderPath)
        picker.onSelect = { [weak self] path in
            guard let self else { return }
            selectedFolderPath = path
            ShareFolderCatalog.rememberUploadFolderPath(path)
            updateFolderButton()
        }
        let navigationController = UINavigationController(rootViewController: picker)
        present(navigationController, animated: true)
    }

    // MARK: - 동작

    @objc private func cancelTapped() {
        if let uploadTask {
            // 남은 항목은 큐에 있으므로 앱이 이어서 올립니다.
            cancelButton.isEnabled = false
            uploadTask.cancel()
            return
        }
        // 받는 중에 그만두면 앱이 나중에 올리지 않게, 이미 받은 것도 큐에서 지웁니다.
        isCancelled = true
        for record in queued {
            try? Self.queue?.markHandedOff(id: record.id)
        }
        queued = []
        let error = NSError(
            domain: "local.cloudvault.share",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "공유를 취소했어요."]
        )
        extensionContext?.cancelRequest(withError: error)
    }

    @objc private func closeTapped() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    @objc private func uploadTapped() {
        guard !isUploading else { return }
        setUploading(true)
        statusLabel.text = "공유한 항목을 받고 있어요."
        Task {
            await performUpload()
        }
    }
}

// MARK: - 올리기

private extension ShareViewController {
    /// 이 설치에 App Group이 없으면 `nil`입니다.
    static var queue: ShareUploadQueue? {
        AppGroup.containerURL.map {
            ShareUploadQueue(directory: $0.appendingPathComponent("ShareUploadQueue", isDirectory: true))
        }
    }

    func setUploading(_ isUploading: Bool) {
        self.isUploading = isUploading
        // 올리는 도중에 쓸어내려 닫히지 않게 합니다.
        isModalInPresentation = isUploading
        uploadButton.isEnabled = !isUploading && !attachments.isEmpty
        cancelButton.isEnabled = true
        folderButton.isEnabled = !isUploading
        if isUploading {
            activityIndicator.startAnimating()
        } else {
            activityIndicator.stopAnimating()
        }
    }

    func performUpload() async {
        defer { setUploading(false) }
        guard let queue = Self.queue else {
            statusLabel.text = "이 설치 방식에서는 공유 공간을 쓸 수 없어요. CloudVault 앱의 올리기를 써 주세요."
            return
        }
        // 공유 화면이 동시에 두 개 떠도 서로 받던 파일을 지우지 않게 따로 둡니다.
        let stagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDirectory) }
        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        } catch {
            statusLabel.text = "업로드 준비 폴더를 만들지 못했어요. 다시 시도해 주세요."
            return
        }

        let provider = await providerTask.value
        let failureMessage = await enqueueAttachments(
            queue: queue,
            stagingDirectory: stagingDirectory,
            claimed: provider != nil
        )
        guard !queued.isEmpty else {
            statusLabel.text = failureMessage ?? "업로드 큐에 넣지 못했어요. 다시 시도해 주세요."
            return
        }
        let records = queued
        queued = []
        guard let provider else {
            finish(message: "항목 \(records.count)개를 받았어요. CloudVault 앱을 열면 올라가요.", failureMessage: failureMessage)
            return
        }
        await uploadDirectly(records, provider: provider, queue: queue, failureMessage: failureMessage)
    }

    /// 받은 항목을 큐에 넣습니다. 실패한 항목만 `attachments`에 남깁니다.
    func enqueueAttachments(
        queue: ShareUploadQueue,
        stagingDirectory: URL,
        claimed: Bool
    ) async -> String? {
        // 큰 동영상이나 iCloud 사진을 받는 동안 앱이 먼저 받은 항목을 가져가지 않게 합니다.
        let keeper = Task {
            while claimed, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(ShareUploadQueue.claimLifetime / 4))
                for record in queued {
                    _ = queue.renewClaim(id: record.id)
                }
            }
        }
        defer { keeper.cancel() }
        var failureMessage: String?
        var failed: [NSItemProvider] = []
        for provider in attachments {
            do {
                let staged = try await stageAttachment(provider, into: stagingDirectory)
                guard !isCancelled else { return nil }
                hasSavedLink = hasSavedLink || staged.fileName == Self.linkFileName
                try queued.append(queue.enqueue(
                    movingFileAt: staged.fileURL,
                    fileName: staged.fileName,
                    targetFolderPath: selectedFolderPath,
                    now: Date(),
                    claimed: claimed
                ))
            } catch {
                failed.append(provider)
                failureMessage = (error as? ShareStagingError)?.koreanMessage
                    ?? "일부 항목을 업로드 큐에 넣지 못했어요."
            }
        }
        // 다시 누르면 실패한 항목만 넣어 같은 파일이 두 번 올라가지 않게 합니다.
        attachments = failed
        return failureMessage
    }

    func uploadDirectly(
        _ records: [SharedItemRecord],
        provider: VaultDriveFileProvider,
        queue: ShareUploadQueue,
        failureMessage: String?
    ) async {
        progressView.progress = 0
        progressView.isHidden = false
        showProgress(0)
        cancelButton.setTitle("나중에 올리기", for: .normal)
        cancelButton.accessibilityLabel = "나중에 올리기"
        cancelButton.isEnabled = true
        let task = Task {
            await ShareDirectUploader(provider: provider, queue: queue).upload(records) { fraction in
                Task { @MainActor in
                    self.showProgress(Float(fraction))
                }
            }
        }
        uploadTask = task
        // 올리는 중에 화면을 잠그거나 다른 앱으로 가도 iOS가 주는 시간만큼 이어서 올립니다.
        let finished = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "share-upload") { @Sendable isExpired in
            if isExpired {
                finished.signal()
            } else {
                finished.wait()
            }
        }
        let result = await task.value
        finished.signal()
        uploadTask = nil
        progressView.isHidden = true
        cancelButton.setTitle("취소", for: .normal)
        cancelButton.accessibilityLabel = "취소"
        if result.remainingCount == 0 {
            let folder = ShareFolderCatalog.displayName(forFolderPath: result.folderPath)
            finish(message: "항목 \(result.uploadedCount)개를 올렸어요. (\(folder))", failureMessage: failureMessage)
        } else if task.isCancelled {
            finish(message: "남은 항목은 CloudVault 앱을 열면 올라가요.", failureMessage: failureMessage)
        } else {
            let uploaded = result.uploadedCount > 0 ? "항목 \(result.uploadedCount)개를 올렸어요. " : ""
            let missed = attachments.isEmpty ? "" : " 일부는 받지 못했어요. \(failureMessage ?? "")"
            showFinal(
                "\(uploaded)\(result.remainingCount)개는 지금 올리지 못했어요. 받아 두었으니 CloudVault 앱을 열면 올라가요.\(missed)"
            )
        }
    }

    func showProgress(_ fraction: Float) {
        // 알림이 순서대로 오지 않아도 뒤로 가지 않게 합니다.
        let value = max(progressView.progress, fraction)
        progressView.progress = value
        statusLabel.text = "보관함에 올리고 있어요. \(Int(value * 100))%"
    }

    /// 모두 받았으면 결과를 잠깐 보여 주고 닫습니다. 받지 못한 항목이 있으면 다시 누를 수 있게 남깁니다.
    func finish(message: String, failureMessage: String?) {
        guard attachments.isEmpty else {
            statusLabel.text = "\(message) 일부는 받지 못했어요. \(failureMessage ?? "")"
            return
        }
        showFinal(hasSavedLink ? "\(message)\n웹페이지는 주소만 저장했어요. 이미지는 길게 눌러 공유해 주세요." : message)
        Task {
            try? await Task.sleep(for: .seconds(hasSavedLink ? 4 : 1))
            closeTapped()
        }
    }

    func showFinal(_ message: String) {
        statusLabel.text = message
        UIAccessibility.post(notification: .announcement, argument: message)
        guard attachments.isEmpty else { return }
        uploadButton.isHidden = true
        cancelButton.setTitle("닫기", for: .normal)
        cancelButton.accessibilityLabel = "닫기"
        cancelButton.removeTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
    }
}

// swiftlint:enable function_body_length
