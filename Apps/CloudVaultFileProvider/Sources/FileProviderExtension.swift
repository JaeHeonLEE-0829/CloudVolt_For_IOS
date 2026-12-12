import FileProvider
import Foundation
import VaultCore

final class FileProviderExtension: NSFileProviderReplicatedExtension {
    override func invalidate() {}

    override func item(
        for identifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
    ) {
        _ = identifier
        _ = request
        _ = VaultCoreModule.appGroupIdentifier
        completionHandler(nil, NSFileProviderError(.noSuchItem))
    }

    override func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
        _ = request
        return FileProviderEnumerator(containerItemIdentifier: containerItemIdentifier)
    }
}
