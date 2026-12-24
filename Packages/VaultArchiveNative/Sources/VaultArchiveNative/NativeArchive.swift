import Foundation

public struct NativeArchiveEntry: Sendable, Equatable {
    /// 압축 안의 경로(NFC, 구분자는 `/`). 안전 검사는 풀 때 한다.
    public var path: String
    public var isDirectory: Bool
    public var size: Int64
    public var isEncrypted: Bool
    public var isSymlink: Bool

    public init(path: String, isDirectory: Bool, size: Int64, isEncrypted: Bool, isSymlink: Bool) {
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.isEncrypted = isEncrypted
        self.isSymlink = isSymlink
    }
}

public enum NativeArchiveError: Error, Equatable, Sendable {
    case needsPassword, wrongPassword, unsupported, corrupt, cancelled, missingVolume
    /// 풀린 크기가 `limit`을 넘거나 기기 저장 공간이 모자란다.
    case outOfSpace
}

/// 7z 목록·풀기 엔진. 전역 상태가 없어 잠금이 필요 없다.
/// RAR은 아직 풀지 못해 `unsupported`를 던진다.
public enum NativeArchive {
    public static func entries(of url: URL, password: String?) throws -> [NativeArchiveEntry] {
        try SevenZipArchive(url: url, password: password, isCancelled: { false }).items.map(\.entry)
    }

    // swiftlint:disable function_parameter_count
    /// `directory` 아래에 푼다. 심볼릭 링크는 만들지 않고 건너뛰며, 같은 경로에 이미 있는 파일은 덮어쓰지 않는다.
    /// 도중에 실패하면 쓰던 파일만 지우므로, 앞서 푼 파일은 호출한 쪽이 `directory`째 정리한다.
    /// - Parameter progress: 지금까지 푼 전체 바이트.
    public static func extract(
        _ url: URL,
        password: String?,
        to directory: URL,
        limit: Int64,
        progress: @escaping @Sendable (Int64) -> Void,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws {
        let archive = try SevenZipArchive(url: url, password: password, isCancelled: isCancelled)
        try SevenZipExtractor(archive: archive, directory: directory, progress: progress).run(limit: limit)
    }

    // swiftlint:enable function_parameter_count
}
