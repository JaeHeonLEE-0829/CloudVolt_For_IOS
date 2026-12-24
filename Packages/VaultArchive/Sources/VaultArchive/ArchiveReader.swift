// swiftlint:disable file_length cyclomatic_complexity function_body_length optional_data_string_conversion opening_brace
import Foundation

/// ZIP/TAR/GZIP/TAR.GZ/BZIP2/TAR.BZ2 목록·추출을 담당하는 자체 엔진.
///
/// 7z/RAR/XZ는 `ArchiveError.unsupportedFormat`으로 명시적으로
/// 거부하며, 향후 어댑터는 `ArchiveEngineProviding` 뒤에 연결한다.
/// 암호화 항목은 `ArchiveError.passwordRequired`로 알린다. 비밀번호로
/// 푸는 일은 앱이 쓰는 `ArchiveFile`이 맡는다.
public struct ArchiveReader: ArchiveEngineProviding {
    /// 목록과 업로드 큐가 감당할 수 있는 항목 수의 상한.
    static let maxEntryCount = 10_000
    static let tooManyEntries = ArchiveError.tooManyEntries(limit: maxEntryCount)

    /// 항목 하나(또는 GZIP 전체)를 풀 때 허용하는 최대 출력 바이트.
    public var maxOutputBytes: Int

    public init(maxOutputBytes: Int = Inflate.defaultMaxOutputBytes) {
        self.maxOutputBytes = maxOutputBytes
    }

    public var supportedFormats: Set<ArchiveFormat> {
        [.zip, .tar, .gzip, .tarGzip, .bzip2, .tarBzip2]
    }

    public func listEntries(
        data: Data,
        fileName: String,
        nameEncoding: ArchiveNameEncodingChoice = .auto
    ) throws -> [ArchiveEntry] {
        try parse(data: data, fileName: fileName, nameEncoding: nameEncoding)
            .map(\.entry)
    }

    /// 항목 하나를 메모리로 추출한다. 링크 항목은 대상 경로 바이트를
    /// 반환하지 않고 `ArchiveError.linkBlocked`를 던진다.
    public func extractEntry(
        data: Data,
        fileName: String,
        entryPath: String,
        nameEncoding: ArchiveNameEncodingChoice = .auto
    ) throws -> Data {
        let entries = try parse(data: data, fileName: fileName, nameEncoding: nameEncoding)
        guard let found = entries.first(where: { $0.entry.path == entryPath }) else {
            throw ArchiveError.entryNotFound(path: entryPath)
        }
        return try extract(found, from: data)
    }

    /// 전체를 대상 폴더에 추출한다.
    ///
    /// 쓰기 전에 모든 항목을 검증한다(Zip Slip 재검증, 링크 차단,
    /// 암호화 항목, 중복/기존 파일 충돌). 기본값은 덮어쓰기 금지이며,
    /// 하나라도 실패하면 아무 파일도 쓰지 않는다.
    /// - Returns: 쓴 파일 URL 목록(디렉터리 제외).
    @discardableResult
    public func extractAll(
        data: Data,
        fileName: String,
        to destinationDirectory: URL,
        nameEncoding: ArchiveNameEncodingChoice = .auto,
        overwrite: Bool = false
    ) throws -> [URL] {
        let entries = try parse(data: data, fileName: fileName, nameEncoding: nameEncoding)
        let validator = ArchivePathSafetyValidator()
        let fileManager = FileManager.default
        let destination = destinationDirectory.standardizedFileURL

        struct Planned {
            var entry: ParsedEntry
            var relativePath: String
            var url: URL
            var contents: Data?
        }
        var planned: [Planned] = []
        var seenPaths: Set<String> = []

        for parsed in entries {
            let entry = parsed.entry
            guard let relativePath = validator.normalizedSafeRelativePath(entry.path) else {
                throw ArchiveError.unsafePath(entry.path)
            }
            if entry.isSymlink || entry.isHardLink {
                throw ArchiveError.linkBlocked(entryPath: entry.path)
            }
            if entry.isEncrypted {
                throw ArchiveError.passwordRequired(entryPath: entry.path)
            }
            let url = destination.appendingPathComponent(relativePath)
            // 정규화 후에도 대상 폴더 안인지 재검증한다.
            let standardized = url.standardizedFileURL
            guard standardized.path == destination.path
                || standardized.path.hasPrefix(destination.path + "/")
            else {
                throw ArchiveError.unsafePath(entry.path)
            }
            if entry.isDirectory {
                planned.append(Planned(
                    entry: parsed,
                    relativePath: relativePath,
                    url: url,
                    contents: nil
                ))
                continue
            }
            guard seenPaths.insert(relativePath).inserted else {
                throw ArchiveError.alreadyExists(path: relativePath)
            }
            if !overwrite, fileManager.fileExists(atPath: url.path) {
                throw ArchiveError.alreadyExists(path: relativePath)
            }
            // 추출 전에 내용까지 풀어 CRC 등을 검증한다(부분 쓰기 방지).
            let contents = try extract(parsed, from: data)
            planned.append(Planned(
                entry: parsed,
                relativePath: relativePath,
                url: url,
                contents: contents
            ))
        }

        try fileManager.createDirectory(
            at: destination, withIntermediateDirectories: true
        )
        var written: [URL] = []
        for item in planned {
            try ensureNoSymlinkComponents(
                destination: destination, relativePath: item.relativePath
            )
            if item.entry.entry.isDirectory {
                try fileManager.createDirectory(
                    at: item.url, withIntermediateDirectories: true
                )
                continue
            }
            try fileManager.createDirectory(
                at: item.url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try ensureNoSymlinkComponents(
                destination: destination, relativePath: item.relativePath
            )
            guard let contents = item.contents else { continue }
            if overwrite {
                try contents.write(to: item.url, options: .atomic)
            } else {
                try contents.write(to: item.url, options: .withoutOverwriting)
            }
            written.append(item.url)
        }
        return written
    }

    /// 대상 폴더 아래 기존 경로 컴포넌트 중 심링크가 있으면 중단한다.
    /// (아카이브 밖 심링크를 경유한 탈출 방지)
    private func ensureNoSymlinkComponents(
        destination: URL,
        relativePath: String
    ) throws {
        var current = destination
        for component in relativePath.split(separator: "/") {
            current.appendPathComponent(String(component))
            let values = try? current.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                throw ArchiveError.unsafePath(relativePath)
            }
        }
    }

    // MARK: - 파싱 디스패치

    private func parse(
        data: Data,
        fileName: String,
        nameEncoding: ArchiveNameEncodingChoice
    ) throws -> [ParsedEntry] {
        let format = ArchiveFormatDetector.detect(fileName: fileName, data: data)
        switch format {
        case .zip:
            return try ZipParser.parse(data: data, nameEncoding: nameEncoding)
        case .tar:
            return try TarParser.parse(data: data, nameEncoding: nameEncoding)
        case .gzip:
            var contents = Data()
            let gzip = try GzipParser.decompress(
                data, maxOutputBytes: maxOutputBytes
            ) { contents.append(contentsOf: $0) }
            let entry = ArchiveEntry(
                path: gzip.fileName ?? Self.gzipEntryName(fileName: fileName),
                size: UInt64(contents.count),
                compressedSize: UInt64(data.count),
                crc32: gzip.crc32
            )
            return [ParsedEntry(entry: entry, payload: .inline(contents))]
        case .tarGzip:
            var tarData = Data()
            _ = try GzipParser.decompress(
                data, maxOutputBytes: maxOutputBytes
            ) { tarData.append(contentsOf: $0) }
            return try Self.tarEntries(
                tarData: tarData, nameEncoding: nameEncoding
            )
        case .bzip2:
            // BZIP2에는 원본 파일명·크기 메타데이터가 없어 전체를 풀어
            // 단일 파일 항목으로 노출한다. CRC는 BZIP2 전용 변형이라
            // IEEE CRC-32 필드에는 넣지 않는다.
            let contents = try BZip2.decompress(
                data, maxOutputBytes: maxOutputBytes
            )
            let entry = ArchiveEntry(
                path: Self.singleFileEntryName(
                    fileName: fileName, suffixes: [".bz2", ".bz"]
                ),
                size: UInt64(contents.count),
                compressedSize: UInt64(data.count)
            )
            return [ParsedEntry(entry: entry, payload: .inline(contents))]
        case .tarBzip2:
            let tarData = try BZip2.decompress(
                data, maxOutputBytes: maxOutputBytes
            )
            return try Self.tarEntries(
                tarData: tarData, nameEncoding: nameEncoding
            )
        case .sevenZip, .rar, .xz, .tarXz, .unknown:
            throw ArchiveError.unsupportedFormat(format)
        }
    }

    /// 해제된 TAR 버퍼를 파싱한다. 항목 내용은 버퍼 기준이라 들고 다닌다.
    private static func tarEntries(
        tarData: Data,
        nameEncoding: ArchiveNameEncodingChoice
    ) throws -> [ParsedEntry] {
        try TarParser.parse(data: tarData, nameEncoding: nameEncoding)
            .map { parsed in
                ParsedEntry(
                    entry: parsed.entry,
                    payload: .inline(try? TarParser.entryData(parsed, from: tarData))
                )
            }
    }

    static func gzipEntryName(fileName: String) -> String {
        singleFileEntryName(
            fileName: fileName, suffixes: [".gz", ".gzip", ".tgz"]
        )
    }

    static func singleFileEntryName(
        fileName: String,
        suffixes: [String]
    ) -> String {
        var name = (fileName as NSString).lastPathComponent
        for suffix in suffixes where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
            break
        }
        return name.isEmpty ? "파일" : name
    }

    private func extract(_ parsed: ParsedEntry, from data: Data) throws -> Data {
        switch parsed.payload {
        case let .zip(zip):
            var output = Data()
            try ZipParser.extract(
                zip, entry: parsed.entry, from: data, maxOutputBytes: maxOutputBytes
            ) { output.append(contentsOf: $0) }
            return output
        case let .tar(range):
            return try TarParser.entryData(
                ParsedEntry(entry: parsed.entry, payload: .tar(range)), from: data
            )
        case let .inline(contents):
            if parsed.entry.isSymlink || parsed.entry.isHardLink {
                throw ArchiveError.linkBlocked(entryPath: parsed.entry.path)
            }
            guard let contents else {
                throw ArchiveError.corrupt("항목 데이터를 읽을 수 없습니다.")
            }
            return contents
        }
    }
}

/// 파싱된 항목 + 추출에 필요한 내부 정보.
struct ParsedEntry {
    enum Payload {
        case zip(ZipEntryInfo)
        case tar(Range<Int>)
        case inline(Data?)
    }

    var entry: ArchiveEntry
    var payload: Payload
}

struct ZipEntryInfo {
    var method: UInt16
    var flags: UInt16
    var localHeaderOffset: UInt64
    var compressedSize: UInt64
    /// 수정 시각(DOS 형식). ZipCrypto가 비밀번호 확인에 쓴다.
    var modificationTime: UInt16
    var isAES: Bool
    /// WinZip AES 확장 필드. 값이 올바르지 않으면 nil이다.
    var aes: (strength: Int, method: UInt16)?
}

// MARK: - 바이트 읽기 도우미

struct ByteReader {
    /// 첫 인덱스가 0이어야 한다.
    let bytes: Data

    func u16(at offset: Int) throws -> UInt16 {
        guard offset >= 0, offset <= bytes.count - 2 else {
            throw ArchiveError.truncated("헤더가 중간에 잘렸습니다.")
        }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    func u32(at offset: Int) throws -> UInt32 {
        guard offset >= 0, offset <= bytes.count - 4 else {
            throw ArchiveError.truncated("헤더가 중간에 잘렸습니다.")
        }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    func u64(at offset: Int) throws -> UInt64 {
        let low = try u32(at: offset)
        let high = try u32(at: offset + 4)
        return UInt64(low) | (UInt64(high) << 32)
    }

    func slice(at offset: Int, count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0, offset <= bytes.count - count else {
            throw ArchiveError.truncated("데이터가 중간에 잘렸습니다.")
        }
        return Array(bytes[offset ..< (offset + count)])
    }
}

// MARK: - ZIP

enum ZipParser {
    static func parse(
        data: Data,
        nameEncoding: ArchiveNameEncodingChoice
    ) throws -> [ParsedEntry] {
        let reader = ByteReader(bytes: data.zeroBased)
        let directory = try locateCentralDirectory(reader: reader)
        guard directory.count <= ArchiveReader.maxEntryCount else {
            throw ArchiveReader.tooManyEntries
        }

        var entries: [ParsedEntry] = []
        var offset = directory.offset
        for _ in 0 ..< directory.count {
            guard try reader.u32(at: offset) == 0x0201_4B50 else {
                throw ArchiveError.corrupt("중앙 디렉터리 서명이 올바르지 않습니다.")
            }
            let flags = try reader.u16(at: offset + 8)
            let method = try reader.u16(at: offset + 10)
            let modificationTime = try reader.u16(at: offset + 12)
            var crc: UInt32? = try reader.u32(at: offset + 16)
            var compressedSize = try UInt64(reader.u32(at: offset + 20))
            var size = try UInt64(reader.u32(at: offset + 24))
            let nameLength = try Int(reader.u16(at: offset + 28))
            let extraLength = try Int(reader.u16(at: offset + 30))
            let commentLength = try Int(reader.u16(at: offset + 32))
            var diskStart = try UInt64(reader.u16(at: offset + 34))
            let externalAttributes = try reader.u32(at: offset + 38)
            var localHeaderOffset = try UInt64(reader.u32(at: offset + 42))

            let nameBytes = try reader.slice(at: offset + 46, count: nameLength)
            let extra = try reader.slice(
                at: offset + 46 + nameLength, count: extraLength
            )

            // ZIP64 extra(0x0001): 0xFFFFFFFF인 필드만 순서대로 채운다.
            var isAES = method == 99
            var aes: (strength: Int, method: UInt16)?
            var extraOffset = 0
            let extraReader = ByteReader(bytes: Data(extra))
            while extraOffset + 4 <= extra.count {
                let tag = try extraReader.u16(at: extraOffset)
                let length = try Int(extraReader.u16(at: extraOffset + 2))
                let bodyStart = extraOffset + 4
                guard bodyStart + length <= extra.count else {
                    throw ArchiveError.corrupt("확장 필드가 잘렸습니다.")
                }
                if tag == 0x0001 {
                    var cursor = bodyStart
                    func next64() throws -> UInt64 {
                        defer { cursor += 8 }
                        guard cursor + 8 <= bodyStart + length else {
                            throw ArchiveError.corrupt("ZIP64 확장 필드가 잘렸습니다.")
                        }
                        return try extraReader.u64(at: cursor)
                    }
                    if size == 0xFFFF_FFFF { size = try next64() }
                    if compressedSize == 0xFFFF_FFFF { compressedSize = try next64() }
                    if localHeaderOffset == 0xFFFF_FFFF {
                        localHeaderOffset = try next64()
                    }
                    if diskStart == 0xFFFF {
                        guard cursor + 4 <= bodyStart + length else {
                            throw ArchiveError.corrupt("ZIP64 확장 필드가 잘렸습니다.")
                        }
                        diskStart = try UInt64(extraReader.u32(at: cursor))
                    }
                } else if tag == 0x9901 {
                    isAES = true
                    if length >= 7, (1 ... 3).contains(extra[bodyStart + 4]) {
                        aes = try (Int(extra[bodyStart + 4]), extraReader.u16(at: bodyStart + 5))
                        // AE-2는 CRC를 적지 않고 HMAC으로만 확인한다.
                        if try extraReader.u16(at: bodyStart) == 2 {
                            crc = nil
                        }
                    }
                }
                extraOffset = bodyStart + length
            }
            guard diskStart == 0 else {
                throw ArchiveError.unsupportedFeature(
                    "분할 ZIP의 다른 파트에 있는 항목은 읽을 수 없습니다. 모든 파트를 합친 뒤 다시 시도해 주세요."
                )
            }

            let hasUTF8Flag = flags & 0x0800 != 0
            let path = try ArchiveNameDecoder.decode(
                bytes: nameBytes, choice: nameEncoding, hasUTF8Flag: hasUTF8Flag
            )
            let unixMode = externalAttributes >> 16
            let fileType = unixMode & 0o170000
            let isSymlink = fileType == 0o120000
            let isDirectory = path.hasSuffix("/") || fileType == 0o040000
            let isEncrypted = flags & 0x0001 != 0 || isAES

            let entry = ArchiveEntry(
                path: path,
                size: size,
                compressedSize: compressedSize,
                isDirectory: isDirectory,
                isSymlink: isSymlink,
                isEncrypted: isEncrypted,
                crc32: crc
            )
            entries.append(ParsedEntry(
                entry: entry,
                payload: .zip(ZipEntryInfo(
                    method: method,
                    flags: flags,
                    localHeaderOffset: localHeaderOffset,
                    compressedSize: compressedSize,
                    modificationTime: modificationTime,
                    isAES: isAES,
                    aes: aes
                ))
            ))
            offset += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    private static func locateCentralDirectory(
        reader: ByteReader
    ) throws -> (offset: Int, count: Int) {
        let bytes = reader.bytes
        guard bytes.count >= 22 else {
            throw ArchiveError.truncated("ZIP 파일이 너무 짧습니다.")
        }
        // EOCD는 주석 최대 65535바이트를 포함해 파일 끝에서 찾는다.
        let searchStart = max(0, bytes.count - (22 + 65_535))
        var eocdOffset: Int?
        var cursor = bytes.count - 22
        while cursor >= searchStart {
            if bytes[cursor] == 0x50, bytes[cursor + 1] == 0x4B,
               bytes[cursor + 2] == 0x05, bytes[cursor + 3] == 0x06
            {
                let commentLength = try Int(reader.u16(at: cursor + 20))
                if cursor + 22 + commentLength == bytes.count {
                    eocdOffset = cursor
                    break
                }
            }
            cursor -= 1
        }
        guard let eocd = eocdOffset else {
            throw ArchiveError.corrupt(
                "ZIP 중앙 디렉터리를 찾을 수 없습니다. 분할 파일의 일부만 있는 경우 모든 파트를 합쳐 주세요."
            )
        }

        let diskNumber = try reader.u16(at: eocd + 4)
        let directoryDisk = try reader.u16(at: eocd + 6)
        var count = try UInt64(reader.u16(at: eocd + 10))
        var directorySize = try UInt64(reader.u32(at: eocd + 12))
        var directoryOffset = try UInt64(reader.u32(at: eocd + 16))
        guard diskNumber == 0, directoryDisk == 0 else {
            throw ArchiveError.unsupportedFeature(
                "다중 디스크 ZIP은 지원하지 않습니다. 모든 파트를 합친 뒤 다시 시도해 주세요."
            )
        }

        // ZIP64 EOCD 로케이터/레코드 확인.
        let needsZip64 = count == 0xFFFF || directorySize == 0xFFFF_FFFF
            || directoryOffset == 0xFFFF_FFFF
        if needsZip64 || (eocd >= 20
            && (try? reader.u32(at: eocd - 20)) == 0x0706_4B50)
        {
            guard eocd >= 20,
                  try reader.u32(at: eocd - 20) == 0x0706_4B50
            else {
                throw ArchiveError.corrupt("ZIP64 로케이터를 찾을 수 없습니다.")
            }
            let zip64Offset = try reader.u64(at: eocd - 20 + 8)
            guard zip64Offset <= UInt64(Int.max) else {
                throw ArchiveError.corrupt("ZIP64 오프셋이 범위를 벗어났습니다.")
            }
            let record = Int(zip64Offset)
            guard try reader.u32(at: record) == 0x0606_4B50 else {
                throw ArchiveError.corrupt("ZIP64 레코드 서명이 올바르지 않습니다.")
            }
            count = try reader.u64(at: record + 32)
            directorySize = try reader.u64(at: record + 40)
            directoryOffset = try reader.u64(at: record + 48)
        }

        guard count <= UInt64(Int.max), directoryOffset <= UInt64(Int.max),
              directorySize <= UInt64(bytes.count),
              directoryOffset + directorySize <= UInt64(bytes.count)
        else {
            throw ArchiveError.corrupt("중앙 디렉터리 위치가 파일 범위를 벗어났습니다.")
        }
        return (Int(directoryOffset), Int(count))
    }
}

extension ZipParser {
    static func extract(
        _ info: ZipEntryInfo,
        entry: ArchiveEntry,
        from data: Data,
        password: ArchivePassword? = nil,
        maxOutputBytes: Int,
        sink: @escaping ([UInt8]) throws -> Void
    ) throws {
        if entry.isSymlink || entry.isHardLink {
            throw ArchiveError.linkBlocked(entryPath: entry.path)
        }
        if entry.isDirectory {
            return
        }
        if entry.isEncrypted, password == nil {
            // 빈 파일은 풀 내용이 없어 비밀번호 없이도 된다.
            guard entry.size == 0 else {
                throw ArchiveError.passwordRequired(entryPath: entry.path)
            }
            return
        }
        guard entry.size <= UInt64(maxOutputBytes) else {
            throw ArchiveError.outputTooLarge(limitBytes: maxOutputBytes)
        }
        let bytes = data.zeroBased
        let reader = ByteReader(bytes: bytes)
        guard info.localHeaderOffset <= UInt64(Int.max) else {
            throw ArchiveError.corrupt("로컬 헤더 오프셋이 범위를 벗어났습니다.")
        }
        let local = Int(info.localHeaderOffset)
        guard try reader.u32(at: local) == 0x0403_4B50 else {
            throw ArchiveError.corrupt("로컬 헤더 서명이 올바르지 않습니다.")
        }
        let localNameLength = try Int(reader.u16(at: local + 26))
        let localExtraLength = try Int(reader.u16(at: local + 28))
        let dataStart = local + 30 + localNameLength + localExtraLength
        // 데이터 디스크립터 플래그(bit 3)가 있어도 중앙 디렉터리의
        // 압축 크기가 권위 있는 값이므로 그대로 슬라이스한다.
        guard dataStart <= bytes.count, info.compressedSize <= UInt64(bytes.count - dataStart) else {
            throw ArchiveError.truncated("데이터가 중간에 잘렸습니다.")
        }
        let range = dataStart ..< dataStart + Int(info.compressedSize)

        let sizeMismatch = ArchiveError.corrupt("'\(entry.path)' 항목의 해제 크기가 헤더와 다릅니다.")
        var byteCount: UInt64 = 0
        var crc: UInt32 = 0xFFFF_FFFF
        let checkedSink: ([UInt8]) throws -> Void = { chunk in
            byteCount += UInt64(chunk.count)
            // 적힌 크기보다 많이 나오면 쓰기 전에 멈춘다.
            guard byteCount <= entry.size else {
                throw sizeMismatch
            }
            crc = ArchiveCRC32.update(crc, with: chunk)
            try sink(chunk)
        }
        var decryptor: (any ZipDecryptor)?
        if entry.isEncrypted, let password {
            decryptor = try ZipDecryption.makeDecryptor(
                password: password, info: info, entry: entry, data: bytes, range: range
            )
        }
        let contents = decryptor?.contents ?? range
        let method = info.aes?.method ?? info.method
        switch method {
        case 0:
            try bytes.forEachChunk(in: contents) { chunk in
                var chunk = chunk
                decryptor?.decrypt(&chunk)
                try checkedSink(chunk)
            }
        case 8:
            // 출력량은 `checkedSink`가 적힌 크기로 막는다.
            _ = try Inflate.decompress(
                bytes[contents], maxOutputBytes: .max, transform: decryptor?.decrypt, sink: checkedSink
            )
        default:
            throw ArchiveError.unsupportedCompressionMethod(
                method: method, entryPath: entry.path
            )
        }
        try decryptor?.finish(from: bytes)
        guard byteCount == entry.size else {
            throw sizeMismatch
        }
        if let expectedCRC = entry.crc32, crc ^ 0xFFFF_FFFF != expectedCRC {
            throw ArchiveError.crcMismatch(entryPath: entry.path)
        }
    }
}

// MARK: - TAR

enum TarParser {
    /// 긴 이름·pax 헤더의 상한. 조작된 크기로 메모리를 크게 잡지 않게 한다.
    private static let maxMetadataBytes: UInt64 = 1_024 * 1_024

    static func parse(
        data: Data,
        nameEncoding: ArchiveNameEncodingChoice
    ) throws -> [ParsedEntry] {
        let bytes = data.zeroBased
        var entries: [ParsedEntry] = []
        var offset = 0
        var pendingLongName: [UInt8]?
        var pendingLongLink: [UInt8]?
        var pendingPaxPath: [UInt8]?
        var pendingPaxLink: [UInt8]?
        var pendingPaxSize: UInt64?

        func stringField(_ range: Range<Int>) -> [UInt8] {
            var field = Array(bytes[range])
            if let nul = field.firstIndex(of: 0) {
                field = Array(field[..<nul])
            }
            return field
        }

        while offset + 512 <= bytes.count {
            let header = Array(bytes[offset ..< (offset + 512)])
            if header.allSatisfy({ $0 == 0 }) {
                break
            }
            try verifyChecksum(header: header)

            let nameBytes = stringField(offset ..< (offset + 100))
            var size = try parseNumericField(
                Array(bytes[(offset + 124) ..< (offset + 136)])
            )
            let typeFlag = bytes[offset + 156]
            let linkBytes = stringField((offset + 157) ..< (offset + 257))
            let isUstar = Array(bytes[(offset + 257) ..< (offset + 262)])
                == Array("ustar".utf8)
            let prefixBytes = isUstar
                ? stringField((offset + 345) ..< (offset + 500)) : []

            let dataStart = offset + 512
            if let paxSize = pendingPaxSize, typeFlag != UInt8(ascii: "x"),
               typeFlag != UInt8(ascii: "g")
            {
                size = paxSize
            }
            guard size <= UInt64(bytes.count) else {
                throw ArchiveError.truncated("TAR 항목 데이터가 잘렸습니다.")
            }
            let paddedSize = Int((size + 511) / 512) * 512
            guard dataStart + paddedSize <= bytes.count
                || dataStart + Int(size) <= bytes.count
            else {
                throw ArchiveError.truncated("TAR 항목 데이터가 잘렸습니다.")
            }
            let contentRange = dataStart ..< (dataStart + Int(size))
            let isMetadata = [UInt8(ascii: "L"), UInt8(ascii: "K"), UInt8(ascii: "x")].contains(typeFlag)
            guard !isMetadata || size <= maxMetadataBytes else {
                throw ArchiveError.corrupt("TAR 확장 헤더가 너무 큽니다.")
            }

            switch typeFlag {
            case UInt8(ascii: "L"):
                pendingLongName = Array(bytes[contentRange])
            case UInt8(ascii: "K"):
                pendingLongLink = Array(bytes[contentRange])
            case UInt8(ascii: "x"):
                let pax = parsePaxRecords(Array(bytes[contentRange]))
                pendingPaxPath = pax["path"]
                pendingPaxLink = pax["linkpath"]
                if let sizeText = pax["size"],
                   let text = String(bytes: sizeText, encoding: .utf8)
                {
                    pendingPaxSize = UInt64(text)
                }
            case UInt8(ascii: "g"):
                break // 전역 pax 헤더는 무시한다.
            default:
                var fullName = pendingPaxPath ?? pendingLongName ?? nameBytes
                if pendingPaxPath == nil, pendingLongName == nil, !prefixBytes.isEmpty {
                    fullName = prefixBytes + [UInt8(ascii: "/")] + nameBytes
                }
                if let nul = fullName.firstIndex(of: 0) {
                    fullName = Array(fullName[..<nul])
                }
                var fullLink = pendingPaxLink ?? pendingLongLink ?? linkBytes
                if let nul = fullLink.firstIndex(of: 0) {
                    fullLink = Array(fullLink[..<nul])
                }
                let path = try ArchiveNameDecoder.decode(
                    bytes: fullName, choice: nameEncoding
                )
                let isDirectory = typeFlag == UInt8(ascii: "5") || path.hasSuffix("/")
                let isSymlink = typeFlag == UInt8(ascii: "2")
                let isHardLink = typeFlag == UInt8(ascii: "1")
                let linkTarget = (isSymlink || isHardLink) && !fullLink.isEmpty
                    ? try ArchiveNameDecoder.decode(bytes: fullLink, choice: nameEncoding)
                    : nil
                let entry = ArchiveEntry(
                    path: path,
                    size: isDirectory ? 0 : size,
                    compressedSize: nil,
                    isDirectory: isDirectory,
                    isSymlink: isSymlink,
                    isHardLink: isHardLink,
                    linkTarget: linkTarget
                )
                entries.append(ParsedEntry(entry: entry, payload: .tar(contentRange)))
                guard entries.count <= ArchiveReader.maxEntryCount else {
                    throw ArchiveReader.tooManyEntries
                }
                pendingLongName = nil
                pendingLongLink = nil
                pendingPaxPath = nil
                pendingPaxLink = nil
                pendingPaxSize = nil
            }
            offset = dataStart + paddedSize
        }
        return entries
    }

    static func entryData(_ parsed: ParsedEntry, from data: Data) throws -> Data {
        if parsed.entry.isSymlink || parsed.entry.isHardLink {
            throw ArchiveError.linkBlocked(entryPath: parsed.entry.path)
        }
        if parsed.entry.isDirectory {
            return Data()
        }
        guard case let .tar(range) = parsed.payload else {
            throw ArchiveError.corrupt("TAR 항목 데이터가 없습니다.")
        }
        let bytes = data.zeroBased
        guard range.upperBound <= bytes.count else {
            throw ArchiveError.truncated("TAR 항목 데이터가 잘렸습니다.")
        }
        return Data(bytes[range])
    }

    private static func verifyChecksum(header: [UInt8]) throws {
        let storedText = header[148 ..< 156]
            .filter { $0 != 0 && $0 != UInt8(ascii: " ") }
        guard let stored = UInt64(String(decoding: storedText, as: UTF8.self), radix: 8)
        else {
            throw ArchiveError.corrupt("TAR 헤더 체크섬을 읽을 수 없습니다.")
        }
        var unsignedSum: UInt64 = 0
        var signedSum: Int64 = 0
        for (index, byte) in header.enumerated() {
            let value: UInt8 = (148 ..< 156).contains(index) ? UInt8(ascii: " ") : byte
            unsignedSum += UInt64(value)
            signedSum += Int64(Int8(bitPattern: value))
        }
        guard stored == unsignedSum || Int64(stored) == signedSum else {
            throw ArchiveError.corrupt("TAR 헤더 체크섬이 일치하지 않습니다.")
        }
    }

    /// 8진수 필드와 GNU base-256 필드를 모두 읽는다.
    private static func parseNumericField(_ field: [UInt8]) throws -> UInt64 {
        guard let first = field.first else { return 0 }
        if first & 0x80 != 0 {
            // base-256: 첫 바이트의 상위 비트를 지우고 빅엔디언으로 읽는다.
            var value = UInt64(first & 0x7F)
            for byte in field.dropFirst() {
                value = (value << 8) | UInt64(byte)
            }
            return value
        }
        let text = field.filter { $0 != 0 && $0 != UInt8(ascii: " ") }
        if text.isEmpty { return 0 }
        guard let value = UInt64(String(decoding: text, as: UTF8.self), radix: 8) else {
            throw ArchiveError.corrupt("TAR 숫자 필드를 읽을 수 없습니다.")
        }
        return value
    }

    /// pax 확장 헤더(`길이 키=값\n` 레코드)를 파싱한다.
    private static func parsePaxRecords(_ bytes: [UInt8]) -> [String: [UInt8]] {
        var records: [String: [UInt8]] = [:]
        var index = 0
        while index < bytes.count {
            guard let space = bytes[index...].firstIndex(of: UInt8(ascii: " ")),
                  let length = Int(String(
                      decoding: bytes[index ..< space], as: UTF8.self
                  )),
                  length <= bytes.count - index, index + length > space
            else { break }
            let record = Array(bytes[(space + 1) ..< (index + length)])
            // 끝의 개행을 뗀다.
            let trimmed = record.last == UInt8(ascii: "\n")
                ? Array(record.dropLast()) : record
            if let equals = trimmed.firstIndex(of: UInt8(ascii: "=")) {
                let key = String(decoding: trimmed[..<equals], as: UTF8.self)
                records[key] = Array(trimmed[(equals + 1)...])
            }
            index += length
        }
        return records
    }
}

// MARK: - GZIP

enum GzipParser {
    /// 멤버를 차례로 풀어 `sink`에 넘기며 CRC/ISIZE를 확인한다.
    /// 첫 멤버의 파일명과 마지막 멤버의 CRC를 돌려준다.
    static func decompress(
        _ data: Data,
        maxOutputBytes: Int,
        sink: @escaping ([UInt8]) throws -> Void
    ) throws -> (fileName: String?, crc32: UInt32) {
        let bytes = data.zeroBased
        var offset = 0
        var fileName: String?
        var totalByteCount = 0
        var lastCRC: UInt32 = 0

        while offset < bytes.count {
            guard bytes.count - offset >= 18 else {
                throw ArchiveError.truncated("GZIP 데이터가 너무 짧습니다.")
            }
            guard bytes[offset] == 0x1F, bytes[offset + 1] == 0x8B else {
                throw ArchiveError.corrupt("GZIP 서명이 올바르지 않습니다.")
            }
            guard bytes[offset + 2] == 8 else {
                throw ArchiveError.unsupportedCompressionMethod(
                    method: UInt16(bytes[offset + 2]), entryPath: "GZIP 데이터"
                )
            }
            let flags = bytes[offset + 3]
            guard flags & 0xE0 == 0 else {
                throw ArchiveError.corrupt("예약된 GZIP 플래그가 설정되어 있습니다.")
            }
            var cursor = offset + 10
            if flags & 0x04 != 0 { // FEXTRA
                guard cursor + 2 <= bytes.count else {
                    throw ArchiveError.truncated("GZIP 확장 필드가 잘렸습니다.")
                }
                let extraLength = Int(bytes[cursor]) | (Int(bytes[cursor + 1]) << 8)
                cursor += 2 + extraLength
                guard cursor <= bytes.count else {
                    throw ArchiveError.truncated("GZIP 확장 필드가 잘렸습니다.")
                }
            }
            if flags & 0x08 != 0 { // FNAME
                guard let end = bytes[cursor...].firstIndex(of: 0) else {
                    throw ArchiveError.truncated("GZIP 파일명이 잘렸습니다.")
                }
                if fileName == nil {
                    fileName = ArchiveNameDecoder.decodeAuto(
                        bytes: Array(bytes[cursor ..< end]), hasUTF8Flag: false
                    )
                }
                cursor = end + 1
            }
            if flags & 0x10 != 0 { // FCOMMENT
                guard let end = bytes[cursor...].firstIndex(of: 0) else {
                    throw ArchiveError.truncated("GZIP 주석이 잘렸습니다.")
                }
                cursor = end + 1
            }
            if flags & 0x02 != 0 { // FHCRC
                guard cursor + 2 <= bytes.count else {
                    throw ArchiveError.truncated("GZIP 헤더 CRC가 잘렸습니다.")
                }
                let stored = UInt32(bytes[cursor]) | (UInt32(bytes[cursor + 1]) << 8)
                let computed = ArchiveCRC32.checksum(Array(bytes[offset ..< cursor]))
                    & 0xFFFF
                guard stored == computed else {
                    throw ArchiveError.corrupt("GZIP 헤더 CRC가 일치하지 않습니다.")
                }
                cursor += 2
            }

            // DEFLATE 스트림을 실제로 풀어 소비 바이트를 알아야
            // 트레일러 위치와 다음 멤버를 찾을 수 있다.
            var memberByteCount = 0
            var memberCRC: UInt32 = 0xFFFF_FFFF
            let consumedBytes = try Inflate.decompress(
                bytes[cursor...], maxOutputBytes: maxOutputBytes - totalByteCount
            ) { chunk in
                memberByteCount += chunk.count
                memberCRC = ArchiveCRC32.update(memberCRC, with: chunk)
                try sink(chunk)
            }
            let trailer = cursor + consumedBytes
            guard trailer + 8 <= bytes.count else {
                throw ArchiveError.truncated("GZIP 트레일러가 잘렸습니다.")
            }
            let reader = ByteReader(bytes: bytes)
            let crc = try reader.u32(at: trailer)
            let isize = try reader.u32(at: trailer + 4)
            guard memberCRC ^ 0xFFFF_FFFF == crc else {
                throw ArchiveError.crcMismatch(entryPath: fileName ?? "GZIP 데이터")
            }
            guard UInt32(truncatingIfNeeded: memberByteCount) == isize else {
                throw ArchiveError.corrupt("GZIP 해제 크기가 ISIZE와 다릅니다.")
            }
            totalByteCount += memberByteCount
            lastCRC = crc
            offset = trailer + 8
        }
        guard offset > 0 else {
            throw ArchiveError.truncated("GZIP 데이터가 비어 있습니다.")
        }
        return (fileName, lastCRC)
    }
}

// swiftlint:enable cyclomatic_complexity function_body_length optional_data_string_conversion opening_brace
