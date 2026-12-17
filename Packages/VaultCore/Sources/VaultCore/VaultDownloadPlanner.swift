import Foundation

/// 보관함 항목을 기기 폴더로 내려받는 배치를 만듭니다.
///
/// 이미 있는 파일은 덮어쓰지 않고 `이름 (1).ext`처럼 새 이름을 씁니다.
public enum VaultDownloadPlanner {
    public struct Plan: Sendable {
        public var batch: TransferBatch
        /// 전송 전에 만들어 둘 폴더입니다(빈 폴더 포함).
        public var directories: [URL]
        public var totalBytes: Int64 {
            batch.totalBytes
        }
    }

    /// - Parameters:
    ///   - roots: 사용자가 고른 항목입니다.
    ///   - candidates: 고른 폴더의 하위 항목을 찾을 전체 목록입니다.
    ///   - exists: 기기 경로에 이미 파일이 있는지 확인합니다.
    public static func plan(
        roots: [VaultBrowserItem],
        candidates: [VaultBrowserItem],
        destination: URL,
        exists: (String) -> Bool
    ) -> Plan {
        let title = roots.count == 1 ? roots[0].name : "\(roots.first?.name ?? "") 외 \(max(0, roots.count - 1))개"
        var batch = TransferBatch(direction: .download, title: title)
        var directories: [URL] = []
        var usedNames: Set<String> = []
        // 폴더와 그 안의 항목을 함께 고르면 폴더 쪽에서 한 번만 받습니다.
        let folderPaths = roots.filter(\.isDirectory).map { $0.path + "/" }
        for root in roots where !folderPaths.contains(where: { root.path.hasPrefix($0) }) {
            guard isSafeName(root.name) else {
                continue
            }
            let name = availableName(root.name) { candidate in
                usedNames.contains(VaultNameValidator.nameKey(candidate))
                    || exists(destination.appendingPathComponent(candidate).path)
            }
            usedNames.insert(VaultNameValidator.nameKey(name))
            let rootURL = destination.appendingPathComponent(name, isDirectory: root.isDirectory)
            guard root.isDirectory else {
                batch.items.append(transferItem(root, batchID: batch.id, relativePath: name, url: rootURL))
                continue
            }
            directories.append(rootURL)
            for item in candidates where item.path.hasPrefix(root.path + "/") {
                let segments = item.path.dropFirst(root.path.count + 1).split(separator: "/").map(String.init)
                guard !segments.isEmpty, segments.allSatisfy(isSafeName) else {
                    continue
                }
                let url = segments.reduce(rootURL) { $0.appendingPathComponent($1) }
                if item.isDirectory {
                    directories.append(url)
                } else {
                    let relativePath = ([name] + segments).joined(separator: "/")
                    batch.items.append(transferItem(item, batchID: batch.id, relativePath: relativePath, url: url))
                }
            }
        }
        return Plan(batch: batch, directories: directories)
    }

    /// 고른 폴더의 표시 이름과, 나중에 다시 열 때 쓸 경로입니다.
    ///
    /// 앱을 업데이트하면 앱 문서 폴더의 절대 경로가 바뀌므로 그 안은 상대 경로로 남깁니다.
    /// `deviceName`은 파일 앱의 "나의 iPhone"·"나의 iPad"에 맞춥니다.
    public static func location(
        of path: String,
        documentsPath: String,
        deviceName: String = "iPhone"
    ) -> (display: String, path: String) {
        func canonical(_ path: String) -> String {
            let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
            return trimmed.hasPrefix("/private/var/") ? String(trimmed.dropFirst("/private".count)) : trimmed
        }
        func display(_ root: String, _ rest: Substring) -> String {
            ([root] + rest.split(separator: "/").map { String($0) }).joined(separator: " › ")
        }
        let folder = canonical(path)
        let documents = canonical(documentsPath)
        if folder == documents || folder.hasPrefix(documents + "/") {
            let relative = folder.dropFirst(documents.count + 1)
            return (display("나의 \(deviceName) › CloudVault", relative), String(relative))
        }
        let roots = [
            ("/Mobile Documents/com~apple~CloudDocs", "iCloud Drive"),
            ("/File Provider Storage", "나의 \(deviceName)"),
        ]
        for (marker, name) in roots {
            if let range = folder.range(of: marker) {
                return (display(name, folder[range.upperBound...]), path)
            }
        }
        return ((folder as NSString).lastPathComponent, path)
    }

    /// "열기"로 보여 줄 위치입니다(앱 문서 폴더 기준 상대 경로 또는 절대 경로).
    ///
    /// 파일 앱은 앱의 최상위 폴더 주소를 무시하고 다른 곳을 엽니다. 거기에 받았으면
    /// 받은 파일이나 폴더를 대신 엽니다.
    public static func openPath(for batch: TransferBatch) -> String {
        if let path = batch.destinationPath, !path.isEmpty {
            return path
        }
        return batch.items.first?.relativePath.split(separator: "/").first.map(String.init) ?? ""
    }

    /// 받을 폴더 밖으로 나가는 이름을 막습니다.
    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private static func availableName(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else {
            return name
        }
        let base = (name as NSString).deletingPathExtension
        let pathExtension = (name as NSString).pathExtension
        var number = 1
        while true {
            let candidate = pathExtension.isEmpty ? "\(base) (\(number))" : "\(base) (\(number)).\(pathExtension)"
            if !isTaken(candidate) {
                return candidate
            }
            number += 1
        }
    }

    private static func transferItem(
        _ item: VaultBrowserItem,
        batchID: String,
        relativePath: String,
        url: URL
    ) -> TransferItem {
        TransferItem(
            batchID: batchID,
            direction: .download,
            name: url.lastPathComponent,
            relativePath: relativePath,
            sourceReference: item.id,
            destinationReference: url.path,
            totalBytes: item.size,
            modifiedAt: item.modifiedAt
        )
    }
}
