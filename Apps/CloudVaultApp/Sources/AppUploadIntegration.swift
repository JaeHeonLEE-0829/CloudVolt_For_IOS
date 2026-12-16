@preconcurrency import PhotosUI
import UIKit
import UniformTypeIdentifiers
import VaultCore
import VaultUI

/// 기기의 파일과 사진을 보관함으로 올리는 연결부입니다(이슈 #36).
///
/// 고른 항목의 사본을 만들어 암호화해 올립니다. 원본은 바꾸지 않고, 보관함에
/// 같은 이름이 있으면 덮어쓰지 않고 새 이름으로 올립니다.
@MainActor
extension AppServiceIntegration {
    func startUpload(
        _ source: UploadSource,
        folderPath: String,
        service: DriveVaultBrowserService
    ) async throws {
        let box = transferEngineBox()
        try await box.prepare()
        let picked = try await UploadPickerPresenter(directory: AppSharedStorage.uploadStagingDirectory)
            .pick(source)
        if !picked.files.isEmpty {
            do {
                let destination = try await service.uploadDestination(path: folderPath)
                try await box.enqueue(VaultUploadPlanner.batch(
                    files: picked.files,
                    folderPath: folderPath,
                    folderID: destination.id,
                    existingNames: destination.names
                ))
            } catch {
                for file in picked.files {
                    try? FileManager.default.removeItem(
                        at: AppSharedStorage.uploadStagingDirectory.appendingPathComponent(file.reference)
                    )
                }
                throw error
            }
            AppActivityLog.log(category: .transfer, message: "올리기 시작 (파일 \(picked.files.count)개)")
        }
        if picked.failedCount > 0 {
            throw AppServiceError.someUploadsUnavailable(picked.failedCount)
        }
    }
}

/// 올릴 파일이나 사진을 고르는 창입니다. 취소하면 빈 결과를 돌려줍니다.
@MainActor
final class UploadPickerPresenter: NSObject {
    struct Picked: Sendable {
        var files: [StagedUploadFile] = []
        var failedCount = 0
    }

    /// 사진 제공자는 한 번에 하나씩만 씁니다.
    private struct Providers: @unchecked Sendable {
        let values: [NSItemProvider]
    }

    private nonisolated let directory: URL
    private var continuation: CheckedContinuation<Picked, Never>?

    init(directory: URL) {
        self.directory = directory
    }

    func pick(_ source: UploadSource) async throws -> Picked {
        guard let presenter = FolderPickerPresenter.topViewController() else {
            throw AppServiceError.destinationPickerUnavailable
        }
        let picker: UIViewController
        switch source {
        case .files:
            let files = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
            files.allowsMultipleSelection = true
            files.shouldShowFileExtensions = true
            files.delegate = self
            picker = files
        case .photos:
            var configuration = PHPickerConfiguration()
            configuration.filter = .any(of: [.images, .videos])
            configuration.selectionLimit = 0
            // 변환하지 않고 원본 그대로 올립니다.
            configuration.preferredAssetRepresentationMode = .current
            let photos = PHPickerViewController(configuration: configuration)
            photos.delegate = self
            picker = photos
        }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            presenter.present(picker, animated: true)
            picker.presentationController?.delegate = self
        }
    }

    private func finish(_ picked: Picked) {
        continuation?.resume(returning: picked)
        continuation = nil
    }

    private nonisolated static func stage(_ providers: Providers, in directory: URL) async -> Picked {
        var picked = Picked()
        for provider in providers.values {
            if let file = await stage(provider, in: directory) {
                picked.files.append(file)
            } else {
                picked.failedCount += 1
            }
        }
        return picked
    }

    // shortcut: Live Photo는 사진만 올립니다. 영상까지 필요하면 두 파일로 나눠 올리세요.
    private nonisolated static func stage(
        _ provider: NSItemProvider,
        in directory: URL
    ) async -> StagedUploadFile? {
        let type = provider.registeredTypeIdentifiers.first { identifier in
            guard let type = UTType(identifier) else {
                return false
            }
            return type.conforms(to: .image) || type.conforms(to: .movie)
        }
        guard let type else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                // 이 블록이 끝나면 원본 임시 파일이 사라지므로 여기서 복사합니다.
                let file = url.flatMap { try? StagedUploadFile.stage($0, in: directory, move: false) }
                continuation.resume(returning: file)
            }
        }
    }
}

extension UploadPickerPresenter: UIDocumentPickerDelegate {
    nonisolated func documentPicker(
        _: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        var picked = Picked()
        for url in urls {
            if let file = try? StagedUploadFile.stage(url, in: directory, move: true) {
                picked.files.append(file)
            } else {
                picked.failedCount += 1
            }
        }
        let result = picked
        Task { @MainActor in
            finish(result)
        }
    }

    nonisolated func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        Task { @MainActor in
            finish(Picked())
        }
    }
}

extension UploadPickerPresenter: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        let providers = Providers(values: results.map(\.itemProvider))
        Task {
            await finish(Self.stage(providers, in: directory))
        }
    }
}

extension UploadPickerPresenter: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_: UIPresentationController) {
        finish(Picked())
    }
}
