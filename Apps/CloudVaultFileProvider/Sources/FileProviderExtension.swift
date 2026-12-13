@preconcurrency import FileProvider
import Foundation
import VaultCore

/// Apple `파일` 앱 통합 익스텐션입니다.
///
/// 실제 보관함 작업은 코어 경계 `VaultFileProviding`에 위임합니다.
/// 이 타깃은 Tier 1(`VaultCrypto`·`DriveClient`·`VaultCore`)만 링크하며
/// `VLCKit`/`librclone`을 절대 포함하지 않습니다(메모리 상한 준수).
///
/// 다운로드·업로드 본문은 코어 경계가 `Data` 단위라
/// `FileProviderMemoryBudget.maxInMemoryDownloadBytes`를 넘는 파일은
/// 한국어 오류로 거절하고 앱에서 열도록 안내합니다. 열거는
/// `maxEnumerationPageSize` 단위로 나눠 전달합니다.
///
/// 제공자가 설정되지 않은 상태(인증 전)에서는 모든 요청을
/// `NSFileProviderError(.notAuthenticated)`로 거절합니다.
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    /// 제공자 팩토리 경계입니다.
    ///
    /// 기본값은 App Group 인증 상태와 공유 Keychain(토큰·Client ID·
    /// 보관함 비밀번호)을 확인해, 로그인·보관함 열기가 끝난 경우에만
    /// 실제 제공자(`VaultDriveFileProvider`)를 만듭니다. 인증 전이면
    /// `nil`이라 모든 요청이 `notAuthenticated`로 거절됩니다.
    /// 테스트에서는 이 값을 교체해 목 제공자를 주입할 수 있습니다.
    nonisolated(unsafe) static var providerFactory: @Sendable () -> (any VaultFileProviding)? = {
        FileProviderProviderFactory.makeProvider()
    }

    var provider: (any VaultFileProviding)? {
        Self.providerFactory()
    }

    required init(domain: NSFileProviderDomain) {
        super.init()
        _ = domain
    }

    func invalidate() {}

    // MARK: - 항목 조회

    func item(
        for identifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        _ = request
        let progress = Progress(totalUnitCount: 1)
        if identifier == .rootContainer {
            completionHandler(VaultFileProviderItem.root, nil)
            progress.completedUnitCount = 1
            return progress
        }
        guard let provider else {
            completionHandler(nil, NSFileProviderError(.notAuthenticated))
            progress.completedUnitCount = 1
            return progress
        }
        let id = identifier.rawValue
        let completionBox = SendableBox(completionHandler)
        let progressBox = SendableBox(progress)
        Task {
            do {
                let model = try await provider.item(id: id)
                completionBox.value(VaultFileProviderItem(model: model), nil)
            } catch {
                completionBox.value(nil, FileProviderKoreanError.map(error))
            }
            progressBox.value.completedUnitCount = 1
        }
        return progress
    }

    func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
        _ = request
        return FileProviderEnumerator(
            containerItemIdentifier: containerItemIdentifier,
            provider: provider
        )
    }

    // MARK: - 다운로드(복호화)

    func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version: NSFileProviderItemVersion?,
        request: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        _ = version
        _ = request
        let progress = Progress(totalUnitCount: 1)
        guard let provider else {
            completionHandler(nil, nil, NSFileProviderError(.notAuthenticated))
            progress.completedUnitCount = 1
            return progress
        }
        let id = itemIdentifier.rawValue
        let taskBox = CancellableTaskBox()
        progress.cancellationHandler = {
            taskBox.cancel()
        }
        let completionBox = SendableBox(completionHandler)
        let progressBox = SendableBox(progress)
        taskBox.task = Task {
            do {
                let model = try await provider.item(id: id)
                // 메모리 상한 가드: 본문을 메모리에 올리기 전에 크기를 봅니다.
                guard model.size <= Int64(FileProviderMemoryBudget.maxInMemoryDownloadBytes) else {
                    completionBox.value(nil, nil, FileProviderKoreanError.fileTooLarge())
                    progressBox.value.completedUnitCount = 1
                    return
                }
                let data = try await provider.downloadData(id: id)
                guard data.count <= FileProviderMemoryBudget.maxInMemoryDownloadBytes else {
                    completionBox.value(nil, nil, FileProviderKoreanError.fileTooLarge())
                    progressBox.value.completedUnitCount = 1
                    return
                }
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
                let destination = directory.appendingPathComponent(
                    model.name.precomposedStringWithCanonicalMapping
                )
                try data.write(to: destination, options: .atomic)
                completionBox.value(destination, VaultFileProviderItem(model: model), nil)
            } catch {
                completionBox.value(nil, nil, FileProviderKoreanError.map(error))
            }
            progressBox.value.completedUnitCount = 1
        }
        return progress
    }
}

/// `@Sendable`이 아닌 완료 핸들러를 `Task`로 넘기기 위한 박스입니다.
///
/// File Provider 완료 핸들러는 프레임워크가 스레드 안전하게 호출할 수
/// 있는 값이라, 캡처 자체는 안전합니다.
final class SendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// `Progress` 취소와 비동기 작업을 잇는 박스입니다.
final class CancellableTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedTask: Task<Void, Never>?

    var task: Task<Void, Never>? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedTask
        }
        set {
            lock.lock()
            storedTask = newValue
            lock.unlock()
        }
    }

    func cancel() {
        task?.cancel()
    }
}
