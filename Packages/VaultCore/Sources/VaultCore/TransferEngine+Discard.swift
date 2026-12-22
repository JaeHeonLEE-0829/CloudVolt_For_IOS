import Foundation

/// 로그아웃할 때 대기열을 버리는 연산입니다.
public extension TransferEngine {
    /// 모든 전송을 멈추고 대기열을 비웁니다. 끝난 뒤에는 이 엔진을 다시 쓰지 마세요.
    ///
    /// 빈 대기열을 먼저 저장하므로, 보내던 조각이 끝나길 기다리는 사이 새 엔진이 생겨도 옛 전송을 잇지 않습니다.
    /// 속도 설정은 계정과 상관없어 남깁니다.
    func discardAll() async throws {
        isDiscarded = true
        let dropped = batches
        batches = []
        for itemID in Array(runningTasks.keys) {
            cancelRunningTask(itemID: itemID)
        }
        await saveChain?.value
        var saveError: Error?
        do {
            try await store?.save(TransferQueueSnapshot(
                perfLevel: perfLevel,
                uploadLimitBytesPerSecond: uploadLimitBytesPerSecond,
                downloadLimitBytesPerSecond: downloadLimitBytesPerSecond
            ))
        } catch {
            saveError = error
        }
        for task in Array(stoppingTasks.values) {
            await task.value
        }
        Self.removePartialDownloads(in: dropped)
        if let saveError {
            throw saveError
        }
    }

    /// 받다 만 파일과 파일이 하나도 없는 폴더를 지웁니다. 다 받은 파일은 그대로 둡니다.
    static func removePartialDownloads(in batches: [TransferBatch]) {
        let unfinished = batches.flatMap(\.items).filter { item in
            item.direction == .download && !item.isDirectory && !item.destinationReference.isEmpty
                && ![.done, .skipped, .cancelled].contains(item.state)
        }
        // 시작하지 않은 항목의 자리에 있는 파일은 우리가 만든 것이 아닙니다.
        for item in unfinished where item.state == .running || item.transferredBytes > 0 {
            try? FileManager.default.removeItem(atPath: item.destinationReference)
        }
        for item in unfinished {
            removeFolderWithoutFiles(of: item)
        }
    }

    /// 폴더째 받던 항목이면 맨 위 폴더를 보고, 받은 파일이 하나도 없을 때만 지웁니다.
    internal static func removeFolderWithoutFiles(of item: TransferItem) {
        let depth = item.relativePath.split(separator: "/").count
        guard depth > 1 else {
            return
        }
        var root = URL(fileURLWithPath: item.destinationReference)
        for _ in 1 ..< depth {
            root.deleteLastPathComponent()
        }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else {
            return
        }
        let contents = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?
            .allObjects as? [URL] ?? []
        let hasFile = contents.contains { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        if !hasFile {
            try? fileManager.removeItem(at: root)
        }
    }
}
