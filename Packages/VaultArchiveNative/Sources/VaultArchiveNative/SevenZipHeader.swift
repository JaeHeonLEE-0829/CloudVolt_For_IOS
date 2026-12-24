// swiftlint:disable cyclomatic_complexity function_body_length type_body_length
import Foundation

struct SevenZipCoder {
    var method: UInt64
    var inputCount: Int
    var properties: [UInt8]
    var unpackSize: Int64 = 0
}

/// 함께 압축된 묶음(고체 블록) 하나.
struct SevenZipFolder {
    struct Packed {
        var offset: Int64 = 0
        var size: Int64 = 0
    }

    var coders: [SevenZipCoder] = []
    /// 입력 번호 → 그 입력을 내는 단계.
    var bindings: [Int: Int] = [:]
    /// 압축 파일에서 바로 읽는 입력 번호(순서대로)와 위치.
    var packedInputs: [Int] = []
    var packed: [Packed] = []
    var mainCoder = 0
    var crc: UInt32?
    var streams: [SevenZipStream] = []

    var unpackSize: Int64 { coders[mainCoder].unpackSize }
}

struct SevenZipStream {
    var size: Int64
    var crc: UInt32?
}

struct SevenZipItem {
    var entry: NativeArchiveEntry
    /// 내용이 있는 항목인지. 있으면 폴더들의 스트림이 순서대로 이어진다.
    var hasStream: Bool
    /// 예전 파일을 지우라는 표시(7z의 anti 항목). 풀 것이 없다.
    var isAnti: Bool
}

/// 압축 파일의 머리글은 믿을 수 없는 입력이다. 모든 개수와 크기를 남은 바이트나 상한과 비교한 뒤에만 메모리를 잡는다.
struct SevenZipHeaderReader {
    static let maxItemCount = 500_000
    private static let maxCoderCount = 16

    private let bytes: [UInt8]
    private var position = 0
    private var end: Int
    let packBase: Int64

    init(bytes: [UInt8], packBase: Int64) {
        self.bytes = bytes
        end = bytes.count
        self.packBase = packBase
    }

    private var remaining: Int { end - position }

    // MARK: - 기본 값

    mutating func byte() throws -> UInt8 {
        guard position < end else { throw NativeArchiveError.corrupt }
        position += 1
        return bytes[position - 1]
    }

    private mutating func bytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= remaining else { throw NativeArchiveError.corrupt }
        position += count
        return Array(bytes[position - count ..< position])
    }

    private mutating func uint32() throws -> UInt32 {
        try bytes(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    private mutating func number() throws -> Int64 {
        let first = try byte()
        var mask: UInt8 = 0x80
        var value: UInt64 = 0
        for index in 0 ..< 8 {
            if first & mask == 0 {
                value |= UInt64(first & (mask - 1)) << UInt64(8 * index)
                break
            }
            value |= try UInt64(byte()) << UInt64(8 * index)
            mask >>= 1
        }
        guard let number = Int64(exactly: value) else { throw NativeArchiveError.corrupt }
        return number
    }

    /// 남은 바이트보다 많을 수 없는 개수.
    private mutating func count(max: Int = maxItemCount) throws -> Int {
        let value = try number()
        guard value <= Int64(max) else { throw NativeArchiveError.unsupported }
        return Int(value)
    }

    private mutating func bits(_ count: Int) throws -> [Bool] {
        let packed = try bytes((count + 7) / 8)
        return (0 ..< count).map { index in
            let mask: UInt8 = 0x80 >> UInt8(index % 8)
            return packed[index / 8] & mask != 0
        }
    }

    private mutating func optionalBits(_ count: Int) throws -> [Bool] {
        try byte() != 0 ? [Bool](repeating: true, count: count) : bits(count)
    }

    private mutating func digests(_ count: Int) throws -> [UInt32?] {
        let defined = try optionalBits(count)
        guard remaining >= defined.count(where: { $0 }) * 4 else { throw NativeArchiveError.corrupt }
        return try defined.map { try $0 ? uint32() : nil }
    }

    private mutating func skipProperty() throws {
        let size = try number()
        guard size <= Int64(remaining) else { throw NativeArchiveError.corrupt }
        position += Int(size)
    }

    // MARK: - 스트림 정보

    mutating func streamsInfo() throws -> [SevenZipFolder] {
        var folders: [SevenZipFolder] = []
        var packed: [SevenZipFolder.Packed] = []
        var hasSubstreams = false
        while true {
            switch try byte() {
            case 0x00:
                if !hasSubstreams {
                    for index in folders.indices {
                        folders[index].streams = [SevenZipStream(size: folders[index].unpackSize, crc: folders[index].crc)]
                    }
                }
                return folders
            case 0x06:
                packed = try packInfo()
            case 0x07:
                folders = try folderInfo()
                try assign(packed, to: &folders)
            case 0x08:
                hasSubstreams = true
                try substreams(&folders)
            default:
                throw NativeArchiveError.corrupt
            }
        }
    }

    private mutating func packInfo() throws -> [SevenZipFolder.Packed] {
        var offset = try packBase.adding(number())
        let count = try count()
        var packed: [SevenZipFolder.Packed] = []
        while true {
            switch try byte() {
            case 0x00:
                guard packed.count == count else { throw NativeArchiveError.corrupt }
                return packed
            case 0x09:
                guard packed.isEmpty else { throw NativeArchiveError.corrupt }
                for _ in 0 ..< count {
                    let size = try number()
                    packed.append(SevenZipFolder.Packed(offset: offset, size: size))
                    offset = try offset.adding(size)
                }
            case 0x0A:
                _ = try digests(count)
            default:
                try skipProperty()
            }
        }
    }

    private mutating func folderInfo() throws -> [SevenZipFolder] {
        guard try byte() == 0x0B else { throw NativeArchiveError.corrupt }
        let count = try count()
        guard try byte() == 0 else { throw NativeArchiveError.unsupported }
        var folders: [SevenZipFolder] = []
        for _ in 0 ..< count { try folders.append(folder()) }
        guard try byte() == 0x0C else { throw NativeArchiveError.corrupt }
        for index in folders.indices {
            for coder in folders[index].coders.indices {
                folders[index].coders[coder].unpackSize = try number()
            }
        }
        while true {
            switch try byte() {
            case 0x00:
                return folders
            case 0x0A:
                for (index, crc) in try digests(count).enumerated() { folders[index].crc = crc }
            default:
                try skipProperty()
            }
        }
    }

    private mutating func folder() throws -> SevenZipFolder {
        var folder = SevenZipFolder()
        let coderCount = try count(max: Self.maxCoderCount)
        guard coderCount > 0 else { throw NativeArchiveError.corrupt }
        var inputCount = 0
        for _ in 0 ..< coderCount {
            let flags = try byte()
            guard flags & 0xC0 == 0 else { throw NativeArchiveError.unsupported }
            let idSize = Int(flags & 0x0F)
            guard idSize <= 8 else { throw NativeArchiveError.unsupported }
            let method = try bytes(idSize).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            var coder = SevenZipCoder(method: method, inputCount: 1, properties: [])
            if flags & 0x10 != 0 {
                coder.inputCount = try count(max: Self.maxCoderCount)
                guard try number() == 1 else { throw NativeArchiveError.unsupported }
            }
            if flags & 0x20 != 0 {
                let size = try number()
                guard size <= 256 else { throw NativeArchiveError.unsupported }
                coder.properties = try bytes(Int(size))
            }
            inputCount += coder.inputCount
            folder.coders.append(coder)
        }
        // 단계마다 출력이 하나이고 한 번만 이어지므로, 남은 하나가 마지막 단계이고 그 위쪽은 항상 나무 모양이다.
        var unbound = Set(0 ..< coderCount)
        for _ in 1 ..< coderCount {
            let input = try count(max: inputCount - 1)
            let output = try count(max: coderCount - 1)
            guard folder.bindings.updateValue(output, forKey: input) == nil, unbound.remove(output) != nil else {
                throw NativeArchiveError.corrupt
            }
        }
        folder.mainCoder = unbound.first ?? 0
        let free = (0 ..< inputCount).filter { folder.bindings[$0] == nil }
        guard !free.isEmpty else { throw NativeArchiveError.corrupt }
        if free.count == 1 {
            folder.packedInputs = free
        } else {
            for _ in free { try folder.packedInputs.append(count(max: inputCount - 1)) }
            guard folder.packedInputs.sorted() == free else { throw NativeArchiveError.corrupt }
        }
        return folder
    }

    private func assign(_ packed: [SevenZipFolder.Packed], to folders: inout [SevenZipFolder]) throws {
        var next = 0
        for index in folders.indices {
            let count = folders[index].packedInputs.count
            guard next + count <= packed.count else { throw NativeArchiveError.corrupt }
            folders[index].packed = Array(packed[next ..< next + count])
            next += count
        }
    }

    private mutating func substreams(_ folders: inout [SevenZipFolder]) throws {
        var counts = [Int](repeating: 1, count: folders.count)
        var id = try byte()
        while id != 0x00, id != 0x09, id != 0x0A {
            if id == 0x0D {
                for index in counts.indices { counts[index] = try count() }
            } else {
                try skipProperty()
            }
            id = try byte()
        }
        guard counts.reduce(0, +) <= Self.maxItemCount else { throw NativeArchiveError.unsupported }
        for (index, count) in counts.enumerated() where count > 0 {
            var rest = folders[index].unpackSize
            for _ in 1 ..< count {
                let size = id == 0x09 ? try number() : 0
                guard size <= rest else { throw NativeArchiveError.corrupt }
                folders[index].streams.append(SevenZipStream(size: size))
                rest -= size
            }
            folders[index].streams.append(SevenZipStream(size: rest))
            if count == 1 { folders[index].streams[0].crc = folders[index].crc }
        }
        if id == 0x09 { id = try byte() }
        while id != 0x00 {
            if id == 0x0A {
                let missing = folders.indices.flatMap { folder in
                    folders[folder].streams.indices
                        .filter { folders[folder].streams[$0].crc == nil }
                        .map { (folder, $0) }
                }
                for ((folder, stream), crc) in try zip(missing, digests(missing.count)) {
                    folders[folder].streams[stream].crc = crc
                }
            } else {
                try skipProperty()
            }
            id = try byte()
        }
    }

    // MARK: - 파일 정보

    /// 머리글 전체(0x01 다음부터).
    mutating func header() throws -> (folders: [SevenZipFolder], items: [SevenZipItem]) {
        var folders: [SevenZipFolder] = []
        var items: [SevenZipItem] = []
        while true {
            switch try byte() {
            case 0x00:
                let streamCount = folders.reduce(0) { $0 + $1.streams.count }
                guard items.count(where: \.hasStream) == streamCount else { throw NativeArchiveError.corrupt }
                return (folders, items)
            case 0x02:
                while try byte() != 0 { try skipProperty() }
            case 0x04:
                folders = try streamsInfo()
            case 0x05:
                items = try filesInfo(folders)
            default:
                throw NativeArchiveError.unsupported
            }
        }
    }

    private mutating func filesInfo(_ folders: [SevenZipFolder]) throws -> [SevenZipItem] {
        let count = try count()
        var names: [String] = []
        var isEmptyStream = [Bool](repeating: false, count: count)
        var isEmptyFile: [Bool] = []
        var isAnti: [Bool] = []
        var attributes = [UInt32?](repeating: nil, count: count)
        let headerEnd = end
        while true {
            let id = try byte()
            guard id != 0x00 else { break }
            let size = try number()
            guard size <= Int64(remaining) else { throw NativeArchiveError.corrupt }
            end = position + Int(size)
            switch id {
            case 0x0E:
                isEmptyStream = try bits(count)
            case 0x0F:
                isEmptyFile = try bits(isEmptyStream.count(where: { $0 }))
            case 0x10:
                isAnti = try bits(isEmptyStream.count(where: { $0 }))
            case 0x11:
                guard try byte() == 0 else { throw NativeArchiveError.unsupported }
                names = try fileNames(count)
            case 0x15:
                let defined = try optionalBits(count)
                guard try byte() == 0 else { throw NativeArchiveError.unsupported }
                for index in 0 ..< count where defined[index] { attributes[index] = try uint32() }
            default:
                break
            }
            position = end
            end = headerEnd
        }
        guard names.count == count else { throw NativeArchiveError.corrupt }

        var streams = folders.lazy.flatMap { folder in
            let isEncrypted = folder.coders.contains { $0.method == SevenZipMethod.aes }
            return folder.streams.lazy.map { (size: $0.size, isEncrypted: isEncrypted) }
        }.makeIterator()
        var emptyIndex = 0
        return try names.enumerated().map { index, name in
            var entry = NativeArchiveEntry(path: name, isDirectory: false, size: 0, isEncrypted: false, isSymlink: false)
            var isAntiItem = false
            if isEmptyStream[index] {
                entry.isDirectory = !(emptyIndex < isEmptyFile.count && isEmptyFile[emptyIndex])
                isAntiItem = emptyIndex < isAnti.count && isAnti[emptyIndex]
                emptyIndex += 1
            } else {
                guard let stream = streams.next() else { throw NativeArchiveError.corrupt }
                entry.size = stream.size
                entry.isEncrypted = stream.isEncrypted
            }
            if let value = attributes[index] {
                // 위쪽 16비트는 유닉스 권한(0x8000 표시), 0x400은 윈도우의 링크(reparse point).
                entry.isSymlink = value & 0x8000 != 0 && value >> 16 & 0xF000 == 0xA000 || value & 0x400 != 0
            }
            return SevenZipItem(entry: entry, hasStream: !isEmptyStream[index], isAnti: isAntiItem)
        }
    }

    private mutating func fileNames(_ count: Int) throws -> [String] {
        guard count <= remaining / 2 else { throw NativeArchiveError.corrupt }
        var names: [String] = []
        names.reserveCapacity(count)
        var units: [UInt16] = []
        while names.count < count {
            guard remaining >= 2 else { throw NativeArchiveError.corrupt }
            let unit = UInt16(bytes[position]) | UInt16(bytes[position + 1]) << 8
            position += 2
            if unit == 0 {
                names.append(String(decoding: units, as: UTF16.self).precomposedStringWithCanonicalMapping)
                units.removeAll(keepingCapacity: true)
            } else {
                units.append(unit)
            }
        }
        return names
    }
}

extension Int64 {
    /// 크기 거짓말로 넘치면 깨진 파일로 본다.
    func adding(_ other: Int64) throws -> Int64 {
        let (sum, overflow) = addingReportingOverflow(other)
        guard !overflow else { throw NativeArchiveError.corrupt }
        return sum
    }
}

// swiftlint:enable cyclomatic_complexity function_body_length type_body_length
