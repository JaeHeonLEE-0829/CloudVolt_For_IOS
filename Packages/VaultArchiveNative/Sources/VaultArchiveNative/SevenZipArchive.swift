// swiftlint:disable cyclomatic_complexity
import Foundation

enum SevenZipMethod {
    static let aes: UInt64 = 0x06F1_0701
    static let copy: UInt64 = 0x00
    static let delta: UInt64 = 0x03
    static let lzma: UInt64 = 0x030101
    static let lzma2: UInt64 = 0x21
    static let x86: Set<UInt64> = [0x04, 0x0303_0103]
    static let bcj2: UInt64 = 0x0303_011B
    static let arm: Set<UInt64> = [0x07, 0x0303_0501]
    static let armThumb: Set<UInt64> = [0x08, 0x0303_0701]
    static let arm64: UInt64 = 0x0A
}

/// 열어서 머리글까지 읽은 7z 파일.
final class SevenZipArchive {
    private static let maxHeaderSize: Int64 = 64 * 1_024 * 1_024
    private static let maxWindowSize: Int64 = 256 * 1_024 * 1_024

    let file: VolumeFile
    private(set) var folders: [SevenZipFolder] = []
    private(set) var items: [SevenZipItem] = []
    private let keys: SevenZipKeys?
    /// 비밀번호로 푼 자료의 검사값이 한 번이라도 맞았는지. 그 뒤의 실패는 비밀번호 탓이 아니다.
    private var isPasswordVerified = false

    init(url: URL, password: String?, isCancelled: @escaping () -> Bool) throws {
        let file = try VolumeFile(url: url, isCancelled: isCancelled)
        self.file = file
        keys = password.flatMap { $0.isEmpty ? nil : SevenZipKeys(password: $0, checkCancelled: file.checkCancelled) }
        try readHeader()
    }

    private func readHeader() throws {
        let signature: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]
        guard file.length >= 32 else { throw file.isSplit ? NativeArchiveError.missingVolume : .corrupt }
        let start = try file.bytes(at: 0, count: 32)
        // RAR 등 다른 형식도 여기서 걸린다.
        guard Array(start[..<6]) == signature else { throw NativeArchiveError.unsupported }
        func value(_ range: Range<Int>) -> UInt64 { start[range].reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        guard CRC32.checksum(Array(start[12...])) == UInt32(value(8 ..< 12)),
              let offset = Int64(exactly: value(12 ..< 20)), let size = Int64(exactly: value(20 ..< 28))
        else { throw NativeArchiveError.corrupt }
        guard size > 0 else { return }
        try file.requireRange(offset.adding(32), size)
        guard size <= Self.maxHeaderSize else { throw NativeArchiveError.unsupported }
        var header = try file.bytes(at: 32 + offset, count: Int(size))
        guard CRC32.checksum(header) == UInt32(value(28 ..< 32)) else { throw NativeArchiveError.corrupt }

        // 머리글 자체가 압축·암호화돼 있으면 풀어서 다시 읽는다.
        for _ in 0 ..< 4 {
            var reader = SevenZipHeaderReader(bytes: header, packBase: 32)
            switch try reader.byte() {
            case 0x01:
                (folders, items) = try reader.header()
                for folder in folders { try check(folder) }
                return
            case 0x17:
                let encoded = try reader.streamsInfo()
                guard encoded.count == 1, let folder = encoded.first else { throw NativeArchiveError.corrupt }
                guard folder.unpackSize <= Self.maxHeaderSize else { throw NativeArchiveError.unsupported }
                try check(folder)
                header = []
                try decode(folder) { source in
                    header = try source.readAll(count: Int(folder.unpackSize))
                    if let crc = folder.crc, CRC32.checksum(header) != crc { throw NativeArchiveError.corrupt }
                    // 검사값이 없으면 머리글 표시로라도 틀린 비밀번호를 거른다.
                    guard header.first == 0x01 || header.first == 0x17 else { throw NativeArchiveError.corrupt }
                    markVerified(folder)
                }
            default:
                throw NativeArchiveError.corrupt
            }
        }
        throw NativeArchiveError.corrupt
    }

    // MARK: - 해제 단계

    var hasPassword: Bool { keys != nil }

    func isEncrypted(_ folder: SevenZipFolder) -> Bool {
        folder.coders.contains { $0.method == SevenZipMethod.aes }
    }

    func markVerified(_ folder: SevenZipFolder) {
        if isEncrypted(folder) { isPasswordVerified = true }
    }

    /// 자료를 읽기 전에 방식·메모리·위치를 모두 확인한다.
    private func check(_ folder: SevenZipFolder) throws {
        var windowSize: Int64 = 0
        for coder in folder.coders {
            let inputCount = coder.method == SevenZipMethod.bcj2 ? 4 : 1
            switch coder.method {
            case SevenZipMethod.lzma:
                guard coder.properties.count == 5 else { throw NativeArchiveError.corrupt }
                windowSize += LZMADecoder.windowSize(
                    dictionary: LZMASource.dictionary(coder.properties), unpackSize: coder.unpackSize
                )
            case SevenZipMethod.lzma2:
                windowSize += try LZMADecoder.windowSize(
                    dictionary: LZMA2Source.dictionary(coder.properties), unpackSize: coder.unpackSize
                )
            case SevenZipMethod.aes:
                _ = try AESProperties(coder.properties)
            case SevenZipMethod.delta:
                guard coder.properties.count == 1 else { throw NativeArchiveError.corrupt }
            case SevenZipMethod.copy, SevenZipMethod.bcj2, SevenZipMethod.arm64:
                break
            default:
                let isKnown = [SevenZipMethod.x86, SevenZipMethod.arm, SevenZipMethod.armThumb]
                    .contains { $0.contains(coder.method) }
                guard isKnown else { throw NativeArchiveError.unsupported }
            }
            guard coder.inputCount == inputCount else { throw NativeArchiveError.corrupt }
        }
        guard windowSize <= Self.maxWindowSize else { throw NativeArchiveError.unsupported }
        for packed in folder.packed { try file.requireRange(packed.offset, packed.size) }
    }

    /// 묶음을 풀 원천을 만들어 `body`에 준다. 암호화된 묶음에서 처음 난 해독 실패는 틀린 비밀번호로 알린다.
    func decode(_ folder: SevenZipFolder, _ body: (any ByteSource) throws -> Void) throws {
        if isEncrypted(folder), keys == nil { throw NativeArchiveError.needsPassword }
        do {
            try body(source(folder, coder: folder.mainCoder))
        } catch NativeArchiveError.corrupt where isEncrypted(folder) && !isPasswordVerified {
            throw NativeArchiveError.wrongPassword
        }
    }

    private func source(_ folder: SevenZipFolder, coder index: Int) throws -> any ByteSource {
        let coder = folder.coders[index]
        let firstInput = folder.coders[..<index].reduce(0) { $0 + $1.inputCount }
        let inputs: [any ByteSource] = try (firstInput ..< firstInput + coder.inputCount).map { input in
            if let upstream = folder.bindings[input] { return try source(folder, coder: upstream) }
            guard let position = folder.packedInputs.firstIndex(of: input) else { throw NativeArchiveError.corrupt }
            let packed = folder.packed[position]
            return PackedSource(file: file, offset: packed.offset, length: packed.size)
        }
        let input = inputs[0]
        switch coder.method {
        case SevenZipMethod.lzma:
            return try LZMASource(upstream: input, properties: coder.properties, unpackSize: coder.unpackSize)
        case SevenZipMethod.lzma2:
            return try LZMA2Source(upstream: input, properties: coder.properties, unpackSize: coder.unpackSize)
        case SevenZipMethod.bcj2:
            return BCJ2Source(inputs, unpackSize: coder.unpackSize)
        case SevenZipMethod.aes:
            guard let keys else { throw NativeArchiveError.needsPassword }
            let properties = try AESProperties(coder.properties)
            let key = try keys.key(salt: properties.salt, power: properties.power)
            let decrypted = try FilterSource(input, transform: Filters.aes(key: key, vector: properties.vector))
            return LimitedSource(decrypted, count: coder.unpackSize)
        case SevenZipMethod.delta:
            return FilterSource(input, transform: Filters.delta(distance: Int(coder.properties[0]) + 1))
        case SevenZipMethod.arm64:
            return FilterSource(input, transform: Filters.arm64())
        case _ where SevenZipMethod.x86.contains(coder.method):
            return FilterSource(input, transform: Filters.x86())
        case _ where SevenZipMethod.arm.contains(coder.method):
            return FilterSource(input, transform: Filters.arm())
        case _ where SevenZipMethod.armThumb.contains(coder.method):
            return FilterSource(input, transform: Filters.armThumb())
        default:
            return input
        }
    }
}

// swiftlint:enable cyclomatic_complexity
