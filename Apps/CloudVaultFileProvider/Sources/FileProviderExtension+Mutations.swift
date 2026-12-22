@preconcurrency import FileProvider
import Foundation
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
        let progress = Progress(totalUnitCount: 1)
        guard let provider else {
            completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated))
            progress.completedUnitCount = 1
            return progress
        }
        let parentID = Self.parentID(from: itemTemplate.parentItemIdentifier)
        let name = itemTemplate.filename.precomposedStringWithCanonicalMapping
        let isDirectory = itemTemplate.contentType == .folder
        let mayAlreadyExist = options.contains(.mayAlreadyExist)
        let taskBox = CancellableTaskBox()
        progress.cancellationHandler = {
            taskBox.cancel()
        }
        let completionBox = SendableBox(completionHandler)
        let progressBox = SendableBox(progress)
        taskBox.task = Task {
            do {
                guard !isDirectory else {
                    // 코어 경계에 폴더 생성 연산이 아직 없어 거절합니다.
                    // 실연동 지점: VaultFileProviding에 폴더 생성이 추가되면 연결하세요.
                    completionBox.value(
                        nil,
                        [],
                        false,
                        FileProviderKoreanError.make(
                            code: 3,
                            message: "파일 앱에서 폴더 만들기는 아직 지원하지 않아요. CloudVault 앱에서 만들어 주세요."
                        )
                    )
                    progressBox.value.completedUnitCount = 1
                    return
                }
                let data = try FileProviderExtension.readContents(at: url)
                // 올리기는 같은 이름의 파일을 교체하므로, 새 파일이면 겹치지 않는 이름을 씁니다.
                let siblings = try await mayAlreadyExist ? [] : provider.children(of: parentID)
                let model = try await provider.uploadData(
                    data,
                    name: MoveConflictPlanner.uniqueName(for: name, existingNames: siblings.map(\.name)),
                    parentID: parentID
                )
                completionBox.value(VaultFileProviderItem(model: model), [], false, nil)
            } catch {
                completionBox.value(nil, [], false, FileProviderKoreanError.map(error))
            }
            progressBox.value.completedUnitCount = 1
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
        let progress = Progress(totalUnitCount: 1)
        guard let provider else {
            completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated))
            progress.completedUnitCount = 1
            return progress
        }
        let id = item.itemIdentifier.rawValue
        let name = item.filename.precomposedStringWithCanonicalMapping
        let parentID = Self.parentID(from: item.parentItemIdentifier)
        let newName = changedFields.contains(.filename) ? name : nil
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
                    name: name,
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

    /// 업로드 본문을 메모리 상한 안에서 읽습니다.
    private static func readContents(at url: URL?) throws -> Data {
        guard let url else { return Data() }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        let size = Int64(values?.fileSize ?? 0)
        guard size <= Int64(FileProviderMemoryBudget.maxInMemoryDownloadBytes) else {
            throw FileProviderKoreanError.fileTooLarge()
        }
        let data = try Data(contentsOf: url)
        guard data.count <= FileProviderMemoryBudget.maxInMemoryDownloadBytes else {
            throw FileProviderKoreanError.fileTooLarge()
        }
        return data
    }

    private struct ModifyRequest: Sendable {
        var provider: any VaultFileProviding
        var id: String
        var name: String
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
        let name = request.name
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
                // 내용 교체는 같은 이름·폴더로 다시 올리는 경계로 위임합니다.
                let data = try readContents(at: contentsURL)
                model = try await provider.uploadData(data, name: name, parentID: parentID)
            }
            if model == nil {
                model = try await provider.item(id: id)
            }
            completionHandler(model.map(VaultFileProviderItem.init(model:)), [], false, nil)
        } catch {
            completionHandler(nil, [], false, FileProviderKoreanError.map(error))
        }
        progress.completedUnitCount = 1
    }
}
