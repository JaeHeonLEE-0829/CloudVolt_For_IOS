import Foundation
import VaultCore

/// 앱 상태를 두는 폴더입니다.
enum AppSharedStorage {
    /// App Group이 있으면 그 폴더를, 없으면(SideStore 설치) 앱 안의 폴더를 씁니다.
    static let container: URL = {
        let fileManager = FileManager.default
        if let group = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: VaultCoreModule.appGroupIdentifier
        ) {
            return group
        }
        let container = URL.applicationSupportDirectory.appendingPathComponent("CloudVault", isDirectory: true)
        var state = container.appendingPathComponent("SharedState", isDirectory: true)
        // 0.2.10까지는 iOS가 언제든 비울 수 있는 임시 폴더에 저장했습니다.
        let oldState = fileManager.temporaryDirectory.appendingPathComponent("SharedState", isDirectory: true)
        if fileManager.fileExists(atPath: oldState.path), !fileManager.fileExists(atPath: state.path) {
            try? fileManager.createDirectory(at: container, withIntermediateDirectories: true)
            try? fileManager.moveItem(at: oldState, to: state)
        }
        try? fileManager.createDirectory(at: state, withIntermediateDirectories: true)
        // 다시 만들 수 있는 큰 색인이 iCloud 백업을 차지하지 않게 합니다.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? state.setResourceValues(values)
        return container
    }()

    /// 공유 시트로 받은 파일이 쌓이는 큐입니다. App Group이 없는 설치에서는 `nil`입니다.
    static var shareQueue: ShareUploadQueue? {
        AppGroup.containerURL.map {
            ShareUploadQueue(directory: $0.appendingPathComponent("ShareUploadQueue", isDirectory: true))
        }
    }

    /// 올릴 파일의 사본을 두는 폴더입니다.
    static var uploadStagingDirectory: URL {
        container.appendingPathComponent("SharedState/Uploads", isDirectory: true)
    }
}
