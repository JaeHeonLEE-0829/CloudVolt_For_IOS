import UIKit
import UniformTypeIdentifiers
import VaultCore

extension ShareViewController {
    static let linkFileName = "공유한 링크.txt"

    struct StagedItem: Sendable {
        var fileName: String
        var fileURL: URL
    }

    enum ShareStagingError: Error {
        case unsupported
        case copyFailed

        var koreanMessage: String {
            switch self {
            case .unsupported:
                "이 형식은 아직 공유로 올릴 수 없어요."
            case .copyFailed:
                "공유한 파일을 복사하지 못했어요. 다시 시도해 주세요."
            }
        }
    }

    func stageAttachment(
        _ provider: NSItemProvider,
        into stagingDirectory: URL
    ) async throws -> StagedItem {
        if Self.isFile(provider), let contentType = Self.contentType(of: provider) {
            do {
                return try await stageFileRepresentation(provider, contentType: contentType, into: stagingDirectory)
            } catch where contentType.conforms(to: .image) {
                return try await stageImageObject(provider, contentType: contentType, into: stagingDirectory)
            }
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let url = try await loadItem(provider, typeIdentifier: UTType.url.identifier) {
                $0 as? URL
            }
            guard let url else { throw ShareStagingError.unsupported }
            if url.isFileURL {
                return try stageFile(at: url, into: stagingDirectory)
            }
            if let file = await downloadLinkedFile(url, into: stagingDirectory) {
                return file
            }
            return try stageText(
                url.absoluteString,
                fileName: Self.linkFileName,
                into: stagingDirectory
            )
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let text = try await loadItem(
                provider,
                typeIdentifier: UTType.plainText.identifier
            ) { $0 as? String }
            guard let text, !text.isEmpty else { throw ShareStagingError.unsupported }
            // 주소를 글자로 보내는 앱도 있습니다. 글 속에 섞인 주소는 글로 둡니다.
            let link = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines), encodingInvalidCharacters: false)
            if let link, link.host() != nil, let file = await downloadLinkedFile(link, into: stagingDirectory) {
                return file
            }
            return try stageText(
                text,
                fileName: "공유한 텍스트.txt",
                into: stagingDirectory
            )
        }
        throw ShareStagingError.unsupported
    }

    /// 파일 내용의 형식입니다. `public.file-url`은 내용이 아니라 주소만 주므로 뺍니다.
    nonisolated static func contentType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            .filter { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        // 글과 이미지를 함께 등록하는 앱이 있어 이미지와 영상을 먼저 고릅니다.
        return types.first { $0.conforms(to: .image) || $0.conforms(to: .audiovisualContent) } ?? types.first
    }

    nonisolated static func isFile(_ provider: NSItemProvider) -> Bool {
        guard let contentType = contentType(of: provider) else { return false }
        return !contentType.conforms(to: .text) || provider.suggestedName != nil
            || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    }

    nonisolated static func isLinkOnly(_ provider: NSItemProvider) -> Bool {
        !isFile(provider) && provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    }

    /// 내용 없이 기기 안의 파일 주소만 넘긴 경우입니다. 폴더는 받지 않습니다.
    func stageFile(at url: URL, into stagingDirectory: URL) throws -> StagedItem {
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else {
            throw ShareStagingError.unsupported
        }
        let destination = stagingDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: url, to: destination)
        return StagedItem(
            fileName: SharedLink.sanitizedFileName(url.lastPathComponent, preferredExtension: nil),
            fileURL: destination
        )
    }

    /// 공유한 주소가 이미지나 파일이면 내려받습니다. 웹페이지이거나 받지 못하면 `nil`입니다.
    func downloadLinkedFile(_ url: URL, into stagingDirectory: URL) async -> StagedItem? {
        guard let address = SharedLink.downloadURL(for: url) else { return nil }
        // 받은 주소가 기기의 캐시나 쿠키에 남지 않게 합니다.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (file, response) = try? await session.download(from: address) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        let name = SharedLink.fileName(
            mimeType: response.mimeType,
            statusCode: (response as? HTTPURLResponse)?.statusCode,
            suggestedName: response.suggestedFilename,
            url: response.url ?? address,
            preferredExtension: response.mimeType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
        )
        let destination = stagingDirectory.appendingPathComponent(UUID().uuidString)
        guard let name, (try? FileManager.default.moveItem(at: file, to: destination)) != nil else {
            return nil
        }
        return StagedItem(fileName: name, fileURL: destination)
    }

    /// 파일 없이 화면의 이미지만 넘기는 앱(스크린샷 편집 화면 등)에서 받습니다.
    func stageImageObject(
        _ provider: NSItemProvider,
        contentType: UTType,
        into stagingDirectory: URL
    ) async throws -> StagedItem {
        let data = try await loadItem(provider, typeIdentifier: contentType.identifier) {
            ($0 as? UIImage)?.pngData()
        }
        guard let data else { throw ShareStagingError.copyFailed }
        let destination = stagingDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: destination)
        return StagedItem(fileName: "공유한 이미지.png", fileURL: destination)
    }

    func stageFileRepresentation(
        _ provider: NSItemProvider,
        contentType: UTType,
        into stagingDirectory: URL
    ) async throws -> StagedItem {
        let destination = stagingDirectory.appendingPathComponent(UUID().uuidString)
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: contentType.identifier) { @Sendable url, _ in
                // 임시 파일은 이 콜백 안에서만 유효하므로 즉시 복사합니다.
                guard let url, (try? FileManager.default.copyItem(at: url, to: destination)) != nil else {
                    continuation.resume(throwing: ShareStagingError.copyFailed)
                    return
                }
                let name = SharedLink.sanitizedFileName(
                    url.lastPathComponent,
                    preferredExtension: contentType.preferredFilenameExtension
                )
                continuation.resume(returning: StagedItem(fileName: name, fileURL: destination))
            }
        }
    }

    func stageText(
        _ text: String,
        fileName: String,
        into stagingDirectory: URL
    ) throws -> StagedItem {
        let destination = stagingDirectory.appendingPathComponent(UUID().uuidString)
        try Data(text.precomposedStringWithCanonicalMapping.utf8).write(to: destination)
        return StagedItem(fileName: fileName, fileURL: destination)
    }

    func loadItem<T: Sendable>(
        _ provider: NSItemProvider,
        typeIdentifier: String,
        transform: @Sendable @escaping (Any?) -> T?
    ) async throws -> T? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { @Sendable item, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    // Any?는 Sendable이 아니므로 콜백 안에서 변환해 넘깁니다.
                    continuation.resume(returning: transform(item))
                }
            }
        }
    }
}
