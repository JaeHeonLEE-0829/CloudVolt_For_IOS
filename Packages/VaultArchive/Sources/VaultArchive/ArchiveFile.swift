import Foundation
import VaultCore

/// 기기에 받아 둔 압축 파일. 앱에서 쓰는 경로다.
///
/// 압축 파일을 메모리에 올리지 않고(mmap) 항목을 하나씩 디스크로 풀어,
/// 압축 파일이나 항목이 커도 메모리는 몇십 MiB 안에 머문다.
public struct ArchiveFile: Sendable {
    /// 압축 파일 안 항목 하나.
    public struct Entry: Sendable {
        public var summary: ArchiveEntrySummary
        let parsed: ParsedEntry
    }

    private enum Layout {
        case zip
        case tar
        case singleFile(ArchiveEntry)
    }

    private let data: Data
    private let layout: Layout

    /// - Parameters:
    ///   - fileName: 형식을 알아내고 GZ·BZ2 항목의 이름을 정하는 원래 이름.
    ///   - workDirectory: TAR.GZ처럼 먼저 통째로 풀어야 하는 형식의 중간 파일을 둘 폴더.
    ///     지우는 일은 호출자가 맡는다.
    ///   - maxExpandedBytes: 그 중간 파일의 크기 상한. 항목을 풀 때의 상한은 계획이 정한다.
    public init(fileURL: URL, fileName: String, workDirectory: URL, maxExpandedBytes: Int) throws {
        let archive = try Data(contentsOf: fileURL, options: .alwaysMapped)
        let format = ArchiveFormatDetector.detect(fileName: fileName, data: archive)
        switch format {
        case .zip:
            data = archive
            layout = .zip
        case .tar:
            data = archive
            layout = .tar
        case .gzip, .tarGzip, .bzip2, .tarBzip2:
            let expandedURL = workDirectory.appendingPathComponent("expanded")
            var innerName: String?
            try Self.writeFile(at: expandedURL) { sink in
                if format == .gzip || format == .tarGzip {
                    innerName = try GzipParser.decompress(
                        archive, maxOutputBytes: maxExpandedBytes, sink: sink
                    ).fileName
                } else {
                    try BZip2.decompress(archive, maxOutputBytes: maxExpandedBytes, sink: sink)
                }
            }
            data = try Data(contentsOf: expandedURL, options: .alwaysMapped)
            if format == .tarGzip || format == .tarBzip2 {
                layout = .tar
            } else {
                let fallbackName = format == .gzip
                    ? ArchiveReader.gzipEntryName(fileName: fileName)
                    : ArchiveReader.singleFileEntryName(fileName: fileName, suffixes: [".bz2", ".bz"])
                layout = .singleFile(ArchiveEntry(
                    path: innerName ?? fallbackName,
                    size: UInt64(data.count),
                    compressedSize: UInt64(archive.count)
                ))
            }
        case .sevenZip, .rar, .xz, .tarXz, .unknown:
            throw ArchiveError.unsupportedFormat(format)
        }
    }

    /// 고른 인코딩으로 이름을 읽은 항목 목록.
    public func entries(nameEncoding: ArchiveNameEncodingChoice) throws -> [Entry] {
        let parsed: [ParsedEntry] = switch layout {
        case .zip:
            try ZipParser.parse(data: data, nameEncoding: nameEncoding)
        case .tar:
            try TarParser.parse(data: data, nameEncoding: nameEncoding)
        case let .singleFile(entry):
            [ParsedEntry(entry: entry, payload: .tar(0 ..< data.count))]
        }
        return parsed.compactMap { parsed in
            let entry = parsed.entry
            // `tar c .`은 맨 앞에 이름 없는 `./` 폴더를 넣는다.
            if entry.isDirectory, entry.path.split(separator: "/").allSatisfy({ $0 == "." }) {
                return nil
            }
            return Entry(
                summary: ArchiveEntrySummary(
                    path: entry.path,
                    isDirectory: entry.isDirectory,
                    uncompressedSize: Int64(clamping: entry.size),
                    compressedSize: Int64(clamping: entry.compressedSize ?? 0),
                    isSymlink: entry.isSymlink || entry.isHardLink,
                    isEncrypted: entry.isEncrypted
                ),
                parsed: parsed
            )
        }
    }

    /// 비밀번호가 맞으면 `stage`에 넘길 값을, 틀리면 nil을 돌려준다.
    ///
    /// 확인 값만으로는 틀린 비밀번호도 통과할 수 있어 가장 작은 파일을 끝까지 풀어 본다.
    /// - Parameter entries: 이 압축 파일의 항목 목록. 어떤 인코딩으로 읽었든 상관없다.
    public func unlock(_ entries: [Entry], password: String) throws -> ArchivePassword? {
        let locked = entries.filter(\.summary.needsPassword)
            .sorted { $0.summary.uncompressedSize < $1.summary.uncompressedSize }
        // 몇 바이트짜리는 틀린 비밀번호로 풀어도 CRC가 우연히 맞을 수 있다.
        guard let probe = locked.first(where: { $0.summary.uncompressedSize >= 16 }) ?? locked.last,
              case let .zip(info) = probe.parsed.payload
        else {
            return nil
        }
        for candidate in ArchivePassword.candidates(for: password) {
            do {
                try ZipParser.extract(
                    info, entry: probe.parsed.entry, from: data, password: candidate, maxOutputBytes: .max
                ) { _ in try Task.checkCancellation() }
                return candidate
            } catch let error as ArchiveError {
                switch error {
                case .unsupportedFeature, .unsupportedCompressionMethod:
                    throw error
                default:
                    continue
                }
            }
        }
        return nil
    }

    /// 계획에 든 파일을 하나씩 풀어 올릴 사본으로 만든다.
    ///
    /// 실패하거나 취소되면 만든 사본을 모두 지운다.
    /// - Parameters:
    ///   - entries: `plan`을 세울 때 쓴 목록 그대로.
    ///   - password: `unlock`이 확인한 비밀번호. 암호가 걸리지 않았으면 nil.
    ///   - progress: 0...1 진행률. 1% 넘게 바뀔 때만 부른다.
    /// - Returns: 계획의 `outputPath`별 사본.
    public func stage(
        _ entries: [Entry],
        plan: ArchiveExtractPlan,
        in directory: URL,
        password: ArchivePassword? = nil,
        progress: @Sendable (Double) async -> Void = { _ in }
    ) async throws -> [String: StagedUploadFile] {
        // 계획은 겹친 폴더 항목만 합치고 파일은 순서까지 그대로 둔다.
        let files = entries.filter { !$0.summary.isDirectory }
        let planned = plan.entries.filter { !$0.isDirectory }
        guard files.count == planned.count else {
            throw ArchiveError.corrupt("항목 목록이 계획과 다릅니다.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var staged: [String: StagedUploadFile] = [:]
        var doneBytes: Int64 = 0
        var reported = 0.0
        do {
            for (file, target) in zip(files, planned) where target.action != .skip {
                try Task.checkCancellation()
                let copy = StagedUploadFile(
                    name: (target.outputPath as NSString).lastPathComponent,
                    reference: UUID().uuidString,
                    byteCount: target.uncompressedSize
                )
                staged[target.outputPath] = copy
                try extract(
                    file,
                    to: directory.appendingPathComponent(copy.reference),
                    password: password,
                    maxOutputBytes: Int(plan.totalExpandedBytes - doneBytes)
                )
                doneBytes += target.uncompressedSize
                let fraction = Double(doneBytes) / Double(max(1, plan.totalExpandedBytes))
                if fraction - reported >= 0.01 {
                    reported = fraction
                    await progress(fraction)
                }
            }
        } catch {
            StagedUploadFile.remove(staged.values, in: directory)
            throw error
        }
        return staged
    }

    private func extract(_ entry: Entry, to url: URL, password: ArchivePassword?, maxOutputBytes: Int) throws {
        let parsed = entry.parsed
        try Self.writeFile(at: url) { sink in
            switch parsed.payload {
            case let .zip(info):
                try ZipParser.extract(
                    info,
                    entry: parsed.entry,
                    from: data,
                    password: password,
                    maxOutputBytes: maxOutputBytes,
                    sink: sink
                )
            case let .tar(range):
                guard !parsed.entry.isSymlink, !parsed.entry.isHardLink else {
                    throw ArchiveError.linkBlocked(entryPath: parsed.entry.path)
                }
                try data.forEachChunk(in: range, sink)
            case .inline:
                throw ArchiveError.corrupt("항목 데이터를 읽을 수 없습니다.")
            }
        }
    }

    /// 조각마다 취소를 확인하며 새 파일에 쓴다.
    private static func writeFile(
        at url: URL,
        _ body: (_ sink: @escaping ([UInt8]) throws -> Void) throws -> Void
    ) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try body { chunk in
            try Task.checkCancellation()
            try handle.write(contentsOf: chunk)
        }
    }
}
