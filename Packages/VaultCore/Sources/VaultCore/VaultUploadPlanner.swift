import Foundation

/// 올리려고 앱 안에 만들어 둔 파일 사본입니다.
public struct StagedUploadFile: Equatable, Sendable {
    public var name: String
    /// 사본 폴더 기준 상대 경로입니다.
    public var reference: String
    public var byteCount: Int64

    public init(name: String, reference: String, byteCount: Int64) {
        self.name = name
        self.reference = reference
        self.byteCount = byteCount
    }

    /// 원본을 사본 폴더에 복사하거나(원본 유지) 옮깁니다(임시 파일).
    public static func stage(_ url: URL, name: String? = nil, in directory: URL, move: Bool) throws -> Self {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let reference = UUID().uuidString
        let copy = directory.appendingPathComponent(reference)
        if move {
            try FileManager.default.moveItem(at: url, to: copy)
        } else {
            try FileManager.default.copyItem(at: url, to: copy)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
        return Self(
            name: name ?? url.lastPathComponent,
            reference: reference,
            byteCount: (attributes[.size] as? NSNumber)?.int64Value ?? 0
        )
    }

    /// 올리지 않게 된 사본을 지웁니다.
    public static func remove(_ files: some Sequence<Self>, in directory: URL) {
        for file in files {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file.reference))
        }
    }
}

/// 기기 파일을 보관함 폴더로 올리는 배치를 만듭니다.
public enum VaultUploadPlanner {
    /// 같은 이름이 있으면 덮어쓰지 않고 `이름 (1).ext`처럼 새 이름을 씁니다.
    public static func batch(
        files: [StagedUploadFile],
        folderPath: String,
        folderID: String,
        existingNames: [String],
        now: Date = Date()
    ) -> TransferBatch {
        let title = files.count == 1 ? files[0].name : "\(files.first?.name ?? "") 외 \(max(0, files.count - 1))개"
        var batch = TransferBatch(direction: .upload, title: title)
        batch.destinationDisplay = destinationDisplay(of: folderPath)
        batch.destinationPath = folderPath
        var names = existingNames
        for file in files {
            let name = MoveConflictPlanner.uniqueName(for: file.name, existingNames: names)
            names.append(name)
            batch.items.append(TransferItem(
                batchID: batch.id,
                direction: .upload,
                name: name,
                sourceReference: file.reference,
                destinationParentID: folderID,
                totalBytes: file.byteCount,
                createdAt: now
            ))
        }
        return batch
    }

    static func destinationDisplay(of folderPath: String) -> String {
        (["보관함"] + VaultPath.segments(of: folderPath)).joined(separator: " › ")
    }

    /// 큐에 남은 전송이 쓰지 않는 사본을 지웁니다(취소하거나 목록에서 지운 전송).
    public static func removeUnusedCopies(in directory: URL, batches: [TransferBatch]) {
        let used = Set(batches.flatMap(\.items).filter { $0.state != .done }.map(\.sourceReference))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        // 이어 올릴 정보(`사본.resume`)는 사본과 함께 남기고 함께 지웁니다.
        let suffix = ".resume"
        for name in names where !used.contains(name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
