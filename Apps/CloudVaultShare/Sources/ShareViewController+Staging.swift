import UIKit
import UniformTypeIdentifiers
import VaultCore

extension ShareViewController {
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
        // `public.file-url`은 파일 내용이 아니라 주소만 주므로 실제 내용 형식을 고릅니다.
        let contentType = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            .first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        let isFile = provider.suggestedName != nil
            || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        if let contentType, isFile || !contentType.conforms(to: .text) {
            return try await stageFileRepresentation(
                provider,
                typeIdentifier: contentType.identifier,
                into: stagingDirectory
            )
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let url = try await loadItem(provider, typeIdentifier: UTType.url.identifier) {
                $0 as? URL
            }
            guard let url else { throw ShareStagingError.unsupported }
            return try stageText(
                url.absoluteString,
                fileName: "공유한 링크.txt",
                into: stagingDirectory
            )
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let text = try await loadItem(
                provider,
                typeIdentifier: UTType.plainText.identifier
            ) { $0 as? String }
            guard let text, !text.isEmpty else { throw ShareStagingError.unsupported }
            return try stageText(
                text,
                fileName: "공유한 텍스트.txt",
                into: stagingDirectory
            )
        }
        throw ShareStagingError.unsupported
    }

    func stageFileRepresentation(
        _ provider: NSItemProvider,
        typeIdentifier: String,
        into stagingDirectory: URL
    ) async throws -> StagedItem {
        let destination = stagingDirectory.appendingPathComponent(UUID().uuidString)
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                // 임시 파일은 이 콜백 안에서만 유효하므로 즉시 복사합니다.
                guard let url, (try? FileManager.default.copyItem(at: url, to: destination)) != nil else {
                    continuation.resume(throwing: ShareStagingError.copyFailed)
                    return
                }
                continuation.resume(
                    returning: StagedItem(fileName: url.lastPathComponent, fileURL: destination)
                )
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
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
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
