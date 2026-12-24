import Foundation

/// 항목을 폴더에 쓴다. 경로는 하나라도 위험하면 아무것도 쓰기 전에 멈춘다.
final class SevenZipExtractor {
    private static let chunkSize = 256 * 1_024

    private let archive: SevenZipArchive
    private let root: String
    private let progress: (Int64) -> Void
    private let buffer = Buffer<UInt8>(count: chunkSize)
    private var createdDirectories: Set<String> = []
    private var writtenByteCount: Int64 = 0

    init(archive: SevenZipArchive, directory: URL, progress: @escaping (Int64) -> Void) {
        self.archive = archive
        root = directory.path
        self.progress = progress
    }

    func run(limit: Int64) throws {
        let paths = try archive.items.map { try Self.safeComponents($0.entry.path) }
        var total: Int64 = 0
        for folder in archive.folders {
            for stream in folder.streams { total = try total.adding(stream.size) }
        }
        guard total <= limit else { throw NativeArchiveError.outOfSpace }
        let isLocked = archive.folders.contains { archive.isEncrypted($0) }
        if isLocked, !archive.hasPassword { throw NativeArchiveError.needsPassword }

        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        for (item, path) in zip(archive.items, paths) where !item.hasStream && !item.isAnti && !item.entry.isSymlink {
            try archive.file.checkCancelled()
            if item.entry.isDirectory {
                try makeDirectory(path)
            } else {
                try writeFile(path) { _ in }
            }
        }

        var streamed = zip(archive.items, paths).lazy.filter(\.0.hasStream).makeIterator()
        for folder in archive.folders where !folder.streams.isEmpty {
            try archive.decode(folder) { source in
                for stream in folder.streams {
                    guard let (item, path) = streamed.next() else { throw NativeArchiveError.corrupt }
                    if item.entry.isSymlink {
                        // 링크는 만들지 않는다. 고체 블록에서 다음 파일로 가려면 읽어 넘겨야 한다.
                        try copy(stream, of: folder, from: source, to: nil)
                    } else {
                        try writeFile(path) { try copy(stream, of: folder, from: source, to: $0) }
                    }
                }
            }
        }
    }

    private func copy(
        _ stream: SevenZipStream,
        of folder: SevenZipFolder,
        from source: any ByteSource,
        to descriptor: Int32?
    ) throws {
        var remaining = stream.size
        var crc = CRC32()
        while remaining > 0 {
            try archive.file.checkCancelled()
            let count = Int(min(remaining, Int64(buffer.count)))
            try source.readFully(into: buffer.base, count: count)
            crc.update(buffer.base, count: count)
            if let descriptor { try Self.writeAll(buffer.base, count: count, to: descriptor) }
            remaining -= Int64(count)
            writtenByteCount += Int64(count)
            progress(writtenByteCount)
        }
        guard let expected = stream.crc else { return }
        guard crc.value == expected else { throw NativeArchiveError.corrupt }
        if stream.size > 0 { archive.markVerified(folder) }
    }

    // MARK: - 쓰기

    /// `..`, 절대 경로, 드라이브 이름을 막는다. 역슬래시도 구분자로 본다(윈도우 도구가 만든 파일).
    static func safeComponents(_ path: String) throws -> [String] {
        let parts = path.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/")
        let isAbsolute = parts[0].isEmpty || parts[0].count == 2 && parts[0].hasSuffix(":")
        let names = parts.filter { !$0.isEmpty && $0 != "." }
        guard !isAbsolute, !names.isEmpty, !names.contains(".."), !path.unicodeScalars.contains("\0") else {
            throw NativeArchiveError.corrupt
        }
        return names
    }

    /// 한 단계씩 만들고, 이미 있으면 링크가 아닌 진짜 폴더인지 확인한다.
    private func makeDirectory(_ components: [String]) throws {
        var path = root
        for component in components {
            path += "/" + component
            guard !createdDirectories.contains(path) else { continue }
            if mkdir(path, 0o755) != 0 {
                guard errno == EEXIST else { throw posixFailure() }
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw NativeArchiveError.corrupt }
            }
            createdDirectories.insert(path)
        }
    }

    private func writeFile(_ components: [String], _ body: (Int32) throws -> Void) throws {
        try makeDirectory(components.dropLast())
        let path = ([root] + components).joined(separator: "/")
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            // 압축 안에 같은 경로가 두 번 있거나 이미 있는 파일이다. 덮어쓰지 않는다.
            if errno == EEXIST { throw NativeArchiveError.corrupt }
            throw posixFailure()
        }
        do {
            defer { close(descriptor) }
            try body(descriptor)
        } catch {
            unlink(path)
            throw error
        }
    }

    private static func writeAll(_ bytes: UnsafePointer<UInt8>, count: Int, to descriptor: Int32) throws {
        var written = 0
        while written < count {
            let result = write(descriptor, bytes + written, count - written)
            if result < 0 {
                guard errno == EINTR else { throw posixFailure() }
            } else {
                written += result
            }
        }
    }
}
