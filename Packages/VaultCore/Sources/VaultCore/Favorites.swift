import Foundation

/// 즐겨찾기 가상 폴더입니다. 보관함 원본 파일은 바뀌지 않습니다.
public struct FavoriteFolder: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var parentID: String?

    public init(id: String, name: String, parentID: String? = nil) {
        self.id = id
        self.name = name
        self.parentID = parentID
    }
}

/// 즐겨찾기에 등록된 보관함 항목 참조입니다.
public struct FavoriteItemReference: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// 보관함 항목 식별자입니다. 로그에 남기지 마세요.
    public var itemID: String
    /// 등록 당시 평문 경로입니다. 이름이 바뀌면 표시용으로만 씁니다.
    public var itemPath: String
    public var isDirectory: Bool
    /// 속한 즐겨찾기 폴더입니다. 루트면 `nil`입니다.
    public var folderID: String?
    public var addedAt: Date

    public init(
        id: String,
        itemID: String,
        itemPath: String,
        isDirectory: Bool,
        folderID: String? = nil,
        addedAt: Date
    ) {
        self.id = id
        self.itemID = itemID
        self.itemPath = VaultPath.normalized(itemPath)
        self.isDirectory = isDirectory
        self.folderID = folderID
        self.addedAt = addedAt
    }
}

/// `favorites.json` 문서입니다. 기기 로컬(App Group)에만 저장합니다.
public struct FavoritesDocument: Codable, Equatable, Sendable {
    public var folders: [FavoriteFolder]
    public var items: [FavoriteItemReference]

    public init(folders: [FavoriteFolder] = [], items: [FavoriteItemReference] = []) {
        self.folders = folders
        self.items = items
    }
}

public enum FavoritesError: Error, Equatable, Sendable, LocalizedError {
    case folderLimitReached
    case itemLimitReached
    case depthLimitReached
    case folderNotFound
    case itemNotFound
    case duplicateItem
    case cycleDetected
    case invalidName(String)

    public var errorDescription: String? {
        switch self {
        case .folderLimitReached:
            "즐겨찾기 폴더는 최대 \(VaultCoreModule.maximumFavoriteFolders)개까지 만들 수 있어요."
        case .itemLimitReached:
            "즐겨찾기 항목은 최대 \(VaultCoreModule.maximumFavoriteItems)개까지 등록할 수 있어요."
        case .depthLimitReached:
            "즐겨찾기 폴더는 최대 \(VaultCoreModule.maximumFavoriteDepth)단계까지 만들 수 있어요."
        case .folderNotFound:
            "즐겨찾기 폴더를 찾을 수 없어요."
        case .itemNotFound:
            "즐겨찾기 항목을 찾을 수 없어요."
        case .duplicateItem:
            "이미 즐겨찾기에 등록된 항목이에요."
        case .cycleDetected:
            "폴더를 자기 하위 폴더로 옮길 수 없어요."
        case let .invalidName(message):
            message
        }
    }
}

/// 즐겨찾기 저장 경계입니다. 실제 파일 위치(App Group)는 어댑터가 정합니다.
public protocol FavoritesStoring: Sendable {
    func loadFavorites() async throws -> FavoritesDocument
    func saveFavorites(_ document: FavoritesDocument) async throws
}

/// JSON 파일 즐겨찾기 저장소입니다. 원자적으로 교체해 손상을 막습니다.
public struct JSONFavoritesStore: FavoritesStoring {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func loadFavorites() async throws -> FavoritesDocument {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return FavoritesDocument()
        }
        let data = try Data(contentsOf: fileURL)
        if data.isEmpty {
            return FavoritesDocument()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(FavoritesDocument.self, from: data)
    }

    public func saveFavorites(_ document: FavoritesDocument) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(document)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL, options: [.atomic])
    }
}

/// 즐겨찾기 엔진입니다. 제한(500폴더/5,000항목/깊이 8/이름 60자)을 강제합니다.
public struct FavoritesEngine: Equatable, Sendable {
    public private(set) var document: FavoritesDocument

    public init(document: FavoritesDocument = FavoritesDocument()) {
        self.document = document
    }

    public var folders: [FavoriteFolder] {
        document.folders
    }

    public var items: [FavoriteItemReference] {
        document.items
    }

    public func folder(id: String) -> FavoriteFolder? {
        document.folders.first { $0.id == id }
    }

    public func childFolders(of parentID: String?) -> [FavoriteFolder] {
        document.folders
            .filter { $0.parentID == parentID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func childItems(of folderID: String?) -> [FavoriteItemReference] {
        document.items
            .filter { $0.folderID == folderID }
            .sorted { $0.addedAt < $1.addedAt }
    }

    /// 폴더 깊이입니다. 루트 직속 폴더가 1단계입니다.
    public func depth(ofFolder id: String) -> Int? {
        var depth = 0
        var current = folder(id: id)
        var visited: Set<String> = []
        while let folder = current {
            guard visited.insert(folder.id).inserted else {
                return nil
            }
            depth += 1
            current = folder.parentID.flatMap { self.folder(id: $0) }
        }
        return depth == 0 ? nil : depth
    }

    @discardableResult
    public mutating func createFolder(
        id: String = UUID().uuidString,
        name rawName: String,
        parentID: String? = nil
    ) throws -> FavoriteFolder {
        guard document.folders.count < VaultCoreModule.maximumFavoriteFolders else {
            throw FavoritesError.folderLimitReached
        }
        if let parentID {
            guard let parentDepth = depth(ofFolder: parentID) else {
                throw FavoritesError.folderNotFound
            }
            guard parentDepth < VaultCoreModule.maximumFavoriteDepth else {
                throw FavoritesError.depthLimitReached
            }
        }
        let siblings = childFolders(of: parentID).map(\.name)
        let name = try validatedFavoriteName(rawName, existingNames: siblings)
        let folder = FavoriteFolder(id: id, name: name, parentID: parentID)
        document.folders.append(folder)
        return folder
    }

    public mutating func renameFolder(id: String, to rawName: String) throws {
        guard let index = document.folders.firstIndex(where: { $0.id == id }) else {
            throw FavoritesError.folderNotFound
        }
        let parentID = document.folders[index].parentID
        let siblings = childFolders(of: parentID).filter { $0.id != id }.map(\.name)
        document.folders[index].name = try validatedFavoriteName(rawName, existingNames: siblings)
    }

    public mutating func moveFolder(id: String, toParent parentID: String?) throws {
        guard let index = document.folders.firstIndex(where: { $0.id == id }) else {
            throw FavoritesError.folderNotFound
        }
        if let parentID {
            guard folder(id: parentID) != nil else {
                throw FavoritesError.folderNotFound
            }
            // 자기 자신이나 하위 폴더 아래로 옮기면 순환이 생깁니다.
            var current: String? = parentID
            while let currentID = current {
                if currentID == id {
                    throw FavoritesError.cycleDetected
                }
                current = folder(id: currentID)?.parentID
            }
            let parentDepth = depth(ofFolder: parentID) ?? 0
            let subtreeHeight = subtreeHeight(ofFolder: id)
            guard parentDepth + subtreeHeight <= VaultCoreModule.maximumFavoriteDepth else {
                throw FavoritesError.depthLimitReached
            }
        }
        let siblings = childFolders(of: parentID).filter { $0.id != id }.map(\.name)
        _ = try validatedFavoriteName(document.folders[index].name, existingNames: siblings)
        document.folders[index].parentID = parentID
    }

    /// 폴더와 그 하위 폴더·항목을 모두 지웁니다. 보관함 원본은 건드리지 않습니다.
    public mutating func deleteFolder(id: String) throws {
        guard folder(id: id) != nil else {
            throw FavoritesError.folderNotFound
        }
        var removed: Set<String> = [id]
        var changed = true
        while changed {
            changed = false
            for folder in document.folders where folder.parentID.map(removed.contains) == true {
                if removed.insert(folder.id).inserted {
                    changed = true
                }
            }
        }
        document.folders.removeAll { removed.contains($0.id) }
        document.items.removeAll { $0.folderID.map(removed.contains) == true }
    }

    @discardableResult
    public mutating func addItem(
        id: String = UUID().uuidString,
        itemID: String,
        itemPath: String,
        isDirectory: Bool,
        folderID: String? = nil,
        addedAt: Date = Date()
    ) throws -> FavoriteItemReference {
        guard document.items.count < VaultCoreModule.maximumFavoriteItems else {
            throw FavoritesError.itemLimitReached
        }
        if let folderID, folder(id: folderID) == nil {
            throw FavoritesError.folderNotFound
        }
        guard !document.items.contains(where: { $0.itemID == itemID && $0.folderID == folderID }) else {
            throw FavoritesError.duplicateItem
        }
        let reference = FavoriteItemReference(
            id: id,
            itemID: itemID,
            itemPath: itemPath,
            isDirectory: isDirectory,
            folderID: folderID,
            addedAt: addedAt
        )
        document.items.append(reference)
        return reference
    }

    public mutating func moveItem(id: String, toFolder folderID: String?) throws {
        guard let index = document.items.firstIndex(where: { $0.id == id }) else {
            throw FavoritesError.itemNotFound
        }
        if let folderID, folder(id: folderID) == nil {
            throw FavoritesError.folderNotFound
        }
        let itemID = document.items[index].itemID
        guard !document.items.contains(where: {
            $0.id != id && $0.itemID == itemID && $0.folderID == folderID
        }) else {
            throw FavoritesError.duplicateItem
        }
        document.items[index].folderID = folderID
    }

    public mutating func removeItem(id: String) throws {
        guard document.items.contains(where: { $0.id == id }) else {
            throw FavoritesError.itemNotFound
        }
        document.items.removeAll { $0.id == id }
    }

    /// 보관함 항목의 등록을 모두 뺍니다.
    public mutating func removeItems(itemIDs: Set<String>) {
        document.items.removeAll { itemIDs.contains($0.itemID) }
    }

    /// 보관함에서 옮기거나 이름을 바꾼 항목의 표시용 경로를 맞춥니다. 바뀐 것이 없으면 `false`입니다.
    @discardableResult
    public mutating func refreshPaths(from items: [String: VaultBrowserItem]) -> Bool {
        var changed = false
        for index in document.items.indices {
            if let path = items[document.items[index].itemID]?.path, path != document.items[index].itemPath {
                document.items[index].itemPath = path
                changed = true
            }
        }
        return changed
    }

    /// 맨 위에서 그 폴더까지의 길입니다(예: `여행 › 2026`).
    public func trailText(ofFolder id: String) -> String {
        var names: [String] = []
        var current = folder(id: id)
        while let folder = current, names.count < VaultCoreModule.maximumFavoriteDepth {
            names.insert(folder.name, at: 0)
            current = folder.parentID.flatMap { self.folder(id: $0) }
        }
        return names.joined(separator: " › ")
    }

    /// 옮겨 갈 수 있는 폴더를 트리 순서로 돌려줍니다. `moving` 폴더와 그 안의 폴더는 뺍니다.
    public func folderOptions(moving: Set<String> = []) -> [FavoriteFolderOption] {
        var options: [FavoriteFolderOption] = []
        func walk(_ parentID: String?, depth: Int) {
            guard depth <= VaultCoreModule.maximumFavoriteDepth else {
                return
            }
            for folder in childFolders(of: parentID) where !moving.contains(folder.id) {
                options.append(FavoriteFolderOption(folder: folder, depth: depth))
                walk(folder.id, depth: depth + 1)
            }
        }
        walk(nil, depth: 1)
        return options
    }

    public func isFavorite(itemID: String) -> Bool {
        document.items.contains { $0.itemID == itemID }
    }

    /// 색인 정보와 대조한 표시 상태입니다. 색인이 없으면 없음으로 오판하지 않습니다.
    public func displayState(
        for reference: FavoriteItemReference,
        indexedItemsByID: [String: VaultBrowserItem]?
    ) -> FavoriteDisplayState {
        guard let indexedItemsByID else {
            return .indexUnavailable(path: reference.itemPath)
        }
        guard let item = indexedItemsByID[reference.itemID] else {
            return .missing(path: reference.itemPath)
        }
        return .available(item)
    }

    private func subtreeHeight(ofFolder id: String) -> Int {
        let children = childFolders(of: id)
        guard !children.isEmpty else {
            return 1
        }
        return 1 + (children.map { subtreeHeight(ofFolder: $0.id) }.max() ?? 0)
    }

    private func validatedFavoriteName(_ rawName: String, existingNames: [String]) throws -> String {
        do {
            return try VaultNameValidator.validatedName(
                rawName,
                maxLength: VaultCoreModule.maximumFavoriteFolderNameLength,
                existingNames: existingNames
            )
        } catch let error as VaultNameError {
            throw FavoritesError.invalidName(error.errorDescription ?? "이름을 확인해 주세요.")
        }
    }
}

/// 폴더 고르기 목록의 한 줄입니다. `depth`는 1부터입니다.
public struct FavoriteFolderOption: Equatable, Identifiable, Sendable {
    public let folder: FavoriteFolder
    public let depth: Int

    public var id: String {
        folder.id
    }
}

/// 즐겨찾기 항목 표시 상태입니다.
public enum FavoriteDisplayState: Equatable, Sendable {
    case available(VaultBrowserItem)
    case missing(path: String)
    case indexUnavailable(path: String)

    public var koreanStatus: String {
        switch self {
        case .available:
            "사용 가능"
        case .missing:
            "보관함에서 찾을 수 없음"
        case .indexUnavailable:
            "색인 확인 전"
        }
    }
}
