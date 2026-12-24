import Foundation

/// 압축 파일 하나, 또는 `이름.7z.001`부터 이어지는 조각들을 한 파일처럼 읽는다.
final class VolumeFile {
    private struct Part {
        var path: String
        var start: Int64
        var end: Int64
    }

    let length: Int64
    let isSplit: Bool
    private let isCancelled: () -> Bool
    private let parts: [Part]
    /// 조각이 많아도 파일 기술자를 하나만 쓴다.
    private var openPart = -1
    private var descriptor: Int32 = -1

    init(url: URL, isCancelled: @escaping () -> Bool) throws {
        let number = url.pathExtension
        isSplit = number.count >= 3 && number.allSatisfy { ("0" ... "9").contains($0) }
        self.isCancelled = isCancelled
        var parts: [Part] = []
        var total: Int64 = 0
        if isSplit {
            let base = url.deletingPathExtension().path
            for index in 1 ... 9_999 {
                let digits = String(index)
                let padding = String(repeating: "0", count: max(0, number.count - digits.count))
                let path = "\(base).\(padding)\(digits)"
                guard let size = try? Self.size(of: path) else { break }
                parts.append(Part(path: path, start: total, end: total + size))
                total += size
            }
            guard !parts.isEmpty else { throw NativeArchiveError.missingVolume }
        } else {
            total = try Self.size(of: url.path)
            parts = [Part(path: url.path, start: 0, end: total)]
        }
        self.parts = parts
        length = total
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// 범위가 파일 밖이면 조각이 빠졌거나 잘린 파일이다.
    func requireRange(_ offset: Int64, _ count: Int64) throws {
        guard offset >= 0, count >= 0, offset <= length, count <= length - offset else {
            throw isSplit ? NativeArchiveError.missingVolume : .corrupt
        }
    }

    func read(at offset: Int64, into bytes: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard !isCancelled() else { throw NativeArchiveError.cancelled }
        guard count > 0, let index = parts.firstIndex(where: { offset >= $0.start && offset < $0.end }) else { return 0 }
        let part = parts[index]
        if openPart != index {
            if descriptor >= 0 { close(descriptor) }
            openPart = -1
            descriptor = open(part.path, O_RDONLY | O_CLOEXEC)
            guard descriptor >= 0 else { throw posixFailure() }
            openPart = index
        }
        let wanted = Int(min(Int64(count), part.end - offset))
        while true {
            let received = pread(descriptor, bytes, wanted, off_t(offset - part.start))
            if received >= 0 { return received }
            guard errno == EINTR else { throw posixFailure() }
        }
    }

    func bytes(at offset: Int64, count: Int) throws -> [UInt8] {
        try requireRange(offset, Int64(count))
        let source = PackedSource(file: self, offset: offset, length: Int64(count))
        return try source.readAll(count: count)
    }

    func checkCancelled() throws {
        if isCancelled() { throw NativeArchiveError.cancelled }
    }

    private static func size(of path: String) throws -> Int64 {
        var info = stat()
        guard stat(path, &info) == 0 else { throw posixFailure() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw NativeArchiveError.unsupported }
        return Int64(info.st_size)
    }
}

/// 방금 실패한 시스템 호출의 오류.
func posixFailure() -> any Error {
    let code = errno
    if code == ENOSPC || code == EDQUOT { return NativeArchiveError.outOfSpace }
    if code == ENAMETOOLONG { return NativeArchiveError.unsupported }
    return POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
}
