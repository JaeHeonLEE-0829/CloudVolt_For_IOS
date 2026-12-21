import Foundation
import Photos
import VaultCore
import VaultMedia
import VaultUI

/// 사진 앱에 저장할 때 쓰는 한도입니다.
enum PhotoSaveLimits {
    /// 한 번에 저장할 수 있는 원본의 최대 바이트 수입니다.
    static let exportFileByteCount: Int64 = 4 * 1_024 * 1_024 * 1_024
    /// 임시 파일과 사진 앱 복사본을 함께 둘 때 남겨 둘 여유 공간입니다.
    static let freeSpaceMarginByteCount: Int64 = 200 * 1_024 * 1_024
}

/// 보관함의 사진·동영상을 사진 앱에 저장하는 연결부입니다.
///
/// - 원본을 복호화해 기기 임시 폴더에 쓴 다음 사진 앱에 넘기고, 끝나면 성공이든
///   실패든 임시 파일을 지웁니다. Drive에는 아무것도 쓰지 않습니다.
/// - 사진 보관함은 "추가만" 권한으로 요청합니다. 앱이 기존 사진을 읽지 않습니다.
/// - 활동 로그에는 종류·걸린 시간·오류 영역/코드만 남깁니다.
@MainActor
extension AppServiceIntegration {
    /// 사진·동영상 원본을 사진 앱에 저장합니다. 실패하면 사용자에게 보여 줄
    /// 문구를 담은 `MediaActionUserError`를 던집니다.
    ///
    /// `onProgress`에는 0...1 진행률을 알립니다. 화면이 저장을 취소하면 작업이 취소되고
    /// 사진 앱에 넘기기 전에 중단해 임시 파일을 지운 뒤 `CancellationError`를 던집니다.
    func saveItemToPhotos(
        _ item: VaultBrowserItem,
        onProgress: @escaping @Sendable (Double) async -> Void = { _ in }
    ) async throws {
        let started = Date()
        do {
            guard !item.isDirectory, item.kind == .image || item.kind == .video else {
                throw MediaActionUserError(message: "사진과 동영상만 사진 앱에 저장할 수 있어요.")
            }
            try Task.checkCancellation()
            guard await Self.requestPhotoAddAuthorization() else {
                throw MediaActionUserError(
                    message: "사진 앱에 저장하려면 설정 앱에서 CloudVault의 사진 추가 권한을 허용해 주세요."
                )
            }
            try Task.checkCancellation()
            let provider = try await mediaProvider()
            let fileURL = try await Self.writePhotoExportFile(
                provider: provider,
                itemID: item.id,
                fileName: item.name,
                onProgress: onProgress
            )
            defer { Self.removePhotoExportFiles() }
            // 복호화를 마쳤더라도 사진 앱에 넘기기 전에 취소했으면 추가하지 않습니다.
            try Task.checkCancellation()
            try await Self.addToPhotoLibrary(fileURL: fileURL, isVideo: item.kind == .video)
            Self.logPhotoSaved(item, started: started)
        } catch {
            // 사용자가 취소한 것은 실패가 아닙니다. 실패 로그를 남기지 않고 그대로 알립니다.
            if Task.isCancelled || error is CancellationError {
                Self.removePhotoExportFiles()
                throw CancellationError()
            }
            Self.logPhotoSaveFailed(item, error: error)
            throw Self.photoSaveUserError(for: error)
        }
    }

    /// 사진·동영상 원본을 공유 시트에 넘길 임시 파일로 만듭니다. 공유가 끝나면 화면이 지우고,
    /// 남더라도 다음 저장·공유나 로그아웃 때 지웁니다.
    func exportItemForSharing(
        _ item: VaultBrowserItem,
        onProgress: @Sendable (Double) async -> Void
    ) async throws -> URL {
        do {
            return try await Self.writePhotoExportFile(
                provider: mediaProvider(),
                itemID: item.id,
                fileName: item.name,
                onProgress: onProgress
            )
        } catch {
            if !(error is CancellationError) {
                AppActivityLog.logFailure(
                    category: .browser,
                    action: "공유할 파일 만들기(종류 \(AppActivityLog.kindText(item)))",
                    error: error
                )
            }
            throw Self.photoSaveUserError(for: error)
        }
    }
}

// MARK: - 격리가 필요 없는 도우미

extension AppServiceIntegration {
    /// 사진 보관함에 "추가만" 권한을 요청합니다. 이미 답한 적이 있으면 묻지 않습니다.
    nonisolated static func requestPhotoAddAuthorization() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// 임시 파일을 사진 앱에 새 항목으로 추가합니다.
    ///
    /// 사진 앱은 변경 블록을 자체 큐에서 부르므로, 이 함수는 메인 액터에
    /// 묶이지 않게 `nonisolated`로 둡니다.
    nonisolated static func addToPhotoLibrary(fileURL: URL, isVideo: Bool) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: isVideo ? .video : .photo, fileURL: fileURL, options: nil)
        }
    }

    /// 사진 앱에 넘길 임시 파일을 두는 폴더입니다. 미리보기 폴더와 따로 둡니다.
    nonisolated static func photoExportRootDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudVaultPhotoExport", isDirectory: true)
    }

    /// 사진 앱에 넘기려고 만든 복호화 임시 파일을 모두 지웁니다.
    nonisolated static func removePhotoExportFiles() {
        try? FileManager.default.removeItem(at: photoExportRootDirectory())
    }

    /// 원본을 구간 단위로 복호화해 임시 파일로 씁니다.
    ///
    /// 쓰기 전에 크기 한도와 기기 여유 공간을 확인하고, 중간에 실패하면 쓰다 만
    /// 파일을 지웁니다.
    nonisolated static func writePhotoExportFile(
        provider: any MediaDataProvider,
        itemID: String,
        fileName: String,
        onProgress: @Sendable (Double) async -> Void = { _ in }
    ) async throws -> URL {
        let plainSize = try await provider.plainSize(itemID: itemID)
        guard plainSize > 0 else {
            throw MediaActionUserError(message: "파일이 비어 있어서 내보낼 수 없어요.")
        }
        guard plainSize <= PhotoSaveLimits.exportFileByteCount else {
            throw MediaActionUserError(message: "파일이 너무 커서 내보낼 수 없어요.")
        }
        // 임시 파일과 사진 앱의 복사본이 잠시 함께 있으므로 두 배가 필요합니다.
        let required = plainSize * 2 + PhotoSaveLimits.freeSpaceMarginByteCount
        if let available = availableTemporaryByteCount(), available < required {
            throw MediaActionUserError(message: "기기 저장 공간이 부족해서 내보낼 수 없어요.")
        }
        removePhotoExportFiles()
        let directory = photoExportRootDirectory()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let baseName = (fileName as NSString).lastPathComponent
        let destination = directory.appendingPathComponent(baseName.isEmpty ? "file" : baseName)
        do {
            try await writePlainFile(
                provider: provider,
                itemID: itemID,
                plainSize: plainSize,
                destination: destination,
                onProgress: onProgress
            )
        } catch {
            removePhotoExportFiles()
            throw error
        }
        return destination
    }

    /// 임시 폴더가 있는 볼륨의 여유 공간입니다. 알 수 없으면 `nil`입니다.
    nonisolated static func availableTemporaryByteCount() -> Int64? {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// 화면에 보여 줄 문구로 바꿉니다. 이미 문구가 정해진 오류와 취소는 그대로 둡니다.
    nonisolated static func photoSaveUserError(for error: Error) -> Error {
        if error is MediaActionUserError || error is CancellationError {
            return error
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain, nsError.code == CocoaError.Code.fileWriteOutOfSpace.rawValue {
            return MediaActionUserError(message: "기기 저장 공간이 부족해서 내보낼 수 없어요.")
        }
        if nsError.domain == PHPhotosErrorDomain {
            return MediaActionUserError(
                message: "사진 앱이 이 파일을 받지 않았어요. 사진 앱이 지원하지 않는 형식일 수 있어요."
            )
        }
        return MediaActionUserError(
            message: "원본을 내려받지 못했어요. 네트워크 연결을 확인하고 다시 시도해 주세요."
        )
    }

    /// 저장 성공을 종류와 걸린 시간만으로 기록합니다. 이미지를 저장한 일은 남기지 않습니다.
    nonisolated static func logPhotoSaved(_ item: VaultBrowserItem, started: Date) {
        guard item.kind != .image else {
            return
        }
        let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
        AppActivityLog.log(
            category: .browser,
            message: "사진 앱 저장 성공 (종류 \(AppActivityLog.kindText(item)), \(seconds)초)"
        )
    }

    /// 저장 실패를 종류와 오류 영역/코드만으로 기록합니다.
    nonisolated static func logPhotoSaveFailed(_ item: VaultBrowserItem, error: Error) {
        if error is CancellationError {
            return
        }
        if let userError = error as? MediaActionUserError {
            AppActivityLog.log(
                category: .browser,
                level: .warning,
                message: "사진 앱 저장 거절 (종류 \(AppActivityLog.kindText(item))): \(userError.message)"
            )
            return
        }
        AppActivityLog.logFailure(
            category: .browser,
            action: "사진 앱 저장(종류 \(AppActivityLog.kindText(item)))",
            error: error
        )
    }
}
