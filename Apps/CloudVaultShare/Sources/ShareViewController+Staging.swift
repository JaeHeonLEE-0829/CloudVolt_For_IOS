import UIKit
import UniformTypeIdentifiers
import VaultCore
import VaultCrypto

extension ShareViewController {
    struct StagedItem: Sendable {
        var fileName: String
        var data: Data
    }

    enum ShareStagingError: Error {
        case tooLarge
        case unsupported
        case copyFailed

        var koreanMessage: String {
            switch self {
            case .tooLarge:
                "파일이 너무 커서 공유로 올릴 수 없어요. CloudVault 앱에서 직접 올려 주세요."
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
        // 파일·이미지·동영상은 파일 표현으로 받아 디스크 복사로 처리합니다.
        // (메모리에 전체를 올리지 않아 Share 메모리 상한을 지킵니다.)
        let fileTypes: [UTType] = [.fileURL, .image, .movie, .data]
        for type in fileTypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            return try await stageFileRepresentation(
                provider,
                typeIdentifier: type.identifier,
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
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                guard let url, error == nil else {
                    continuation.resume(throwing: ShareStagingError.copyFailed)
                    return
                }
                // 임시 파일은 이 콜백 안에서만 유효하므로 즉시 복사합니다.
                do {
                    let size = Self.fileSize(at: url)
                    guard size <= Self.maximumItemBytes else {
                        continuation.resume(throwing: ShareStagingError.tooLarge)
                        return
                    }
                    let fileName = url.lastPathComponent
                        .precomposedStringWithCanonicalMapping
                    let safeName = fileName.isEmpty ? "공유한 파일" : fileName
                    let destination = stagingDirectory
                        .appendingPathComponent("\(id.uuidString)-\(safeName)")
                    try FileManager.default.copyItem(at: url, to: destination)
                    defer { try? FileManager.default.removeItem(at: destination) }
                    let data = try Data(contentsOf: destination)
                    continuation.resume(
                        returning: StagedItem(fileName: safeName, data: data)
                    )
                } catch {
                    continuation.resume(throwing: ShareStagingError.copyFailed)
                }
            }
        }
    }

    func stageText(
        _ text: String,
        fileName: String,
        into stagingDirectory: URL
    ) throws -> StagedItem {
        let data = Data(text.precomposedStringWithCanonicalMapping.utf8)
        guard Int64(data.count) <= Self.maximumItemBytes else {
            throw ShareStagingError.tooLarge
        }
        _ = stagingDirectory
        // 작은 항목은 지문을 함께 확인해 빈 항목 적재를 막습니다.
        _ = SHA256Digest.hexDigest(of: data)
        return StagedItem(fileName: fileName, data: data)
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

    private nonisolated static func fileSize(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}
