@preconcurrency import FileProvider
import Foundation
import UniformTypeIdentifiers
import VaultCore

extension FileProviderExtension {
    // swiftlint:disable:next function_parameter_count
    func createItem(
        basedOn itemTemplate: NSFileProviderItem,
        fields: NSFileProviderItemFields,
        contents url: URL?,
        options: NSFileProviderCreateItemOptions,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        _ = fields
        _ = request
        let progress = Progress(totalUnitCount: 100)
        guard let provider else {
            completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated))
            progress.completedUnitCount = 100
            return progress
        }
        let contentType: UTType? = itemTemplate.contentType
        // Pages 문서 같은 꾸러미도 폴더로 만들고, 안의 파일은 시스템이 하나씩 넘겨줍니다.
        let newItem = VaultFileProviderNewItem(
            name: itemTemplate.filename,
            parentID: Self.parentID(from: itemTemplate.parentItemIdentifier),
            isDirectory: contentType?.conforms(to: .directory) ?? false,
            contents: url,
            mayAlreadyExist: options.contains(.mayAlreadyExist)
        )
        let taskBox = CancellableTaskBox()
        progress.cancellationHandler = {
            taskBox.cancel()
        }
        let completionBox = SendableBox(completionHandler)
        let progressBox = SendableBox(progress)
        taskBox.task = Task {
            do {
                let model = try await provider.create(newItem) { fraction in
                    progressBox.value.completedUnitCount = Int64(fraction * 100)
                }
                completionBox.value(model.map(VaultFileProviderItem.init(model:)), [], false, nil)
            } catch {
                completionBox.value(nil, [], false, FileProviderKoreanError.map(error))
            }
            progressBox.value.completedUnitCount = 100
        }
        return progress
    }

    // MARK: - 수정(이동·이름변경·내용 교체)

    // swiftlint:disable:next function_parameter_count
    func modifyItem(
        _ item: NSFileProviderItem,
        baseVersion version: NSFileProviderItemVersion,
        changedFields: NSFileProviderItemFields,
        contents newContents: URL?,
        options: NSFileProviderModifyItemOptions,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        _ = version
        _ = options
        _ = request
        let progress = Progress(totalUnitCount: 100)
        guard let provider else {
            completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated))
            progress.completedUnitCount = 100
            return progress
        }
        let id = item.itemIdentifier.rawValue
        let parentID = Self.parentID(from: item.parentItemIdentifier)
        let newName = changedFields.contains(.filename) ? item.filename : nil
        let movesParent = changedFields.contains(.parentItemIdentifier)
        let contentsURL = changedFields.contains(.contents) ? newContents : nil
        let taskBox = CancellableTaskBox()
        progress.cancellationHandler = {
            taskBox.cancel()
        }
        let completionBox = SendableBox(completionHandler)
        let progressBox = SendableBox(progress)
        taskBox.task = Task {
            await FileProviderExtension.performModify(
                ModifyRequest(
                    provider: provider,
                    id: id,
                    parentID: parentID,
                    newName: newName,
                    movesParent: movesParent,
                    contentsURL: contentsURL
                ),
                progress: progressBox.value,
                completionHandler: completionBox.value
            )
        }
        return progress
    }

    // MARK: - 삭제

    func deleteItem(
        identifier: NSFileProviderItemIdentifier,
        baseVersion version: NSFileProviderItemVersion,
        options: NSFileProviderDeleteItemOptions,
        request: NSFileProviderRequest,
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        _ = version
        _ = options
        _ = request
        let progress = Progress(totalUnitCount: 1)
        guard let provider else {
            completionHandler(NSFileProviderError(.notAuthenticated))
            progress.completedUnitCount = 1
            return progress
        }
        let id = identifier.rawValue
        let taskBox = CancellableTaskBox()
        progress.cancellationHandler = {
            taskBox.cancel()
        }
        let completionBox = SendableBox(completionHandler)
        let progressBox = SendableBox(progress)
        taskBox.task = Task {
            do {
                try await provider.delete(id: id)
                completionBox.value(nil)
            } catch {
                completionBox.value(FileProviderKoreanError.map(error))
            }
            progressBox.value.completedUnitCount = 1
        }
        return progress
    }

    // MARK: - 도우미

    /// 시스템 부모 식별자를 코어 `parentID`(루트면 `nil`)로 바꿉니다.
    private static func parentID(
        from identifier: NSFileProviderItemIdentifier
    ) -> String? {
        switch FileProviderIdentifierMapping.coreIdentifier(from: identifier) {
        case .root, .workingSet:
            nil
        case let .item(id):
            id
        }
    }

    private struct ModifyRequest: Sendable {
        var provider: any VaultFileProviding
        var id: String
        var parentID: String?
        var newName: String?
        var movesParent: Bool
        var contentsURL: URL?
    }

    private static func performModify(
        _ request: ModifyRequest,
        progress: Progress,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) async {
        let provider = request.provider
        let id = request.id
        let parentID = request.parentID
        let newName = request.newName
        let movesParent = request.movesParent
        let contentsURL = request.contentsURL
        do {
            var model: VaultFileProviderItemModel?
            if newName != nil || movesParent {
                model = try await provider.move(id: id, toParentID: parentID, newName: newName)
            }
            if let contentsURL {
                let progressBox = SendableBox(progress)
                model = try await provider.replaceContents(id: id, with: contentsURL) { fraction in
                    progressBox.value.completedUnitCount = Int64(fraction * 100)
                }
            }
            if model == nil {
                model = try await provider.item(id: id)
            }
            completionHandler(model.map(VaultFileProviderItem.init(model:)), [], false, nil)
        } catch {
            completionHandler(nil, [], false, FileProviderKoreanError.map(error))
        }
        progress.completedUnitCount = 100
    }
}
