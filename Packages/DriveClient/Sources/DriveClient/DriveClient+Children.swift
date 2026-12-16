import Foundation

public extension DriveClient {
    /// 여러 폴더의 직속 항목을 한꺼번에 조회합니다. 어느 폴더의 것인지는 `parents`로 구분합니다.
    ///
    /// 폴더마다 따로 요청하면 큰 보관함은 한 시간 가까이 걸려, 50개씩 묶어 동시에 4개까지 보냅니다.
    func listChildren(ofFolderIDs folderIDs: [String]) async throws -> [DriveFile] {
        let groups = stride(from: 0, to: folderIDs.count, by: 50).map {
            Array(folderIDs[$0 ..< min($0 + 50, folderIDs.count)])
        }
        var files: [DriveFile] = []
        for start in stride(from: 0, to: groups.count, by: 4) {
            try await withThrowingTaskGroup(of: [DriveFile].self) { tasks in
                for group in groups[start ..< min(start + 4, groups.count)] {
                    tasks.addTask { try await listChildren(ofFolderGroup: group) }
                }
                for try await found in tasks {
                    files += found
                }
            }
        }
        return files
    }

    private func listChildren(ofFolderGroup folderIDs: [String]) async throws -> [DriveFile] {
        let parents = folderIDs
            .map { "'\(DriveListOptions.escapeQueryValue($0))' in parents" }
            .joined(separator: " or ")
        let files = try await listAllFiles(
            options: DriveListOptions(
                trashed: false,
                additionalQuery: "(\(parents))",
                orderBy: nil,
                fields: "nextPageToken,incompleteSearch,files(id,name,mimeType,size,modifiedTime,parents)"
            )
        )
        guard files.isEmpty, folderIDs.count > 1 else {
            return files
        }
        // Drive는 묶음 조회에 가끔 빈 결과를 잘못 돌려줍니다(rclone도 같은 확인을 합니다).
        // 항목을 빠뜨리지 않게 하나씩 다시 묻습니다.
        var checked: [DriveFile] = []
        for folderID in folderIDs {
            checked += try await listChildren(ofFolderGroup: [folderID])
        }
        return checked
    }
}
