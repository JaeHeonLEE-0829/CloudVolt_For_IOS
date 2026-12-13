import Foundation
import VaultCrypto

// MARK: - 동영상 블록 캐시 계획

/// 동영상 스트리밍용 1MB 블록 캐시의 블록 배치 규칙입니다(PRD 5.5).
///
/// 처음 열 때는 HEAD 2블록 + TAIL 1블록을 먼저 받고(메타데이터가 양끝에
/// 있는 컨테이너 대응), 재생 위치 주변은 SPAN 2블록까지 함께 유지합니다.
public enum VideoBlockCachePlanner {
    /// 블록 하나의 바이트 수(1MiB)입니다.
    public static let blockByteCount: Int64 = 1_024 * 1_024
    /// 처음 받을 때 확보하는 앞부분 블록 수입니다.
    public static let headBlockCount = 2
    /// 처음 받을 때 확보하는 뒷부분 블록 수입니다.
    public static let tailBlockCount = 1
    /// 재생 위치 앞뒤로 함께 유지하는 블록 수입니다.
    public static let spanBlockCount = 2
    /// 블록 캐시 전체 상한(64MiB)입니다.
    public static let maxCacheByteCount: Int64 = 64 * 1_024 * 1_024

    /// 파일 전체 블록 수입니다. 빈 파일은 0입니다.
    public static func blockCount(fileSize: Int64) -> Int {
        guard fileSize > 0 else { return 0 }
        return Int((fileSize + blockByteCount - 1) / blockByteCount)
    }

    /// 바이트 범위가 걸치는 블록 인덱스들입니다. 범위는 파일 안으로 잘립니다.
    public static func blocks(forByteRange range: Range<Int64>, fileSize: Int64) -> [Int] {
        guard fileSize > 0 else { return [] }
        let lower = max(0, range.lowerBound)
        let upper = min(fileSize, range.upperBound)
        guard lower < upper else { return [] }
        let first = Int(lower / blockByteCount)
        let last = Int((upper - 1) / blockByteCount)
        return Array(first ... last)
    }

    /// 처음 열 때 먼저 받을 HEAD + TAIL 블록입니다(중복 제거, 오름차순).
    public static func initialBlocks(fileSize: Int64) -> [Int] {
        let count = blockCount(fileSize: fileSize)
        guard count > 0 else { return [] }
        var blocks = Set<Int>()
        for index in 0 ..< min(headBlockCount, count) {
            blocks.insert(index)
        }
        for index in max(0, count - tailBlockCount) ..< count {
            blocks.insert(index)
        }
        return blocks.sorted()
    }

    /// 재생 위치가 속한 블록과 앞뒤 SPAN 블록입니다(파일 범위로 잘림).
    public static func spanBlocks(aroundByteOffset offset: Int64, fileSize: Int64) -> [Int] {
        let count = blockCount(fileSize: fileSize)
        guard count > 0 else { return [] }
        let clampedOffset = min(max(0, offset), fileSize - 1)
        let center = Int(clampedOffset / blockByteCount)
        let lower = max(0, center - spanBlockCount)
        let upper = min(count - 1, center + spanBlockCount)
        return Array(lower ... upper)
    }

    /// 재생 위치 다음 블록부터 미리 받을 블록입니다.
    public static func prefetchBlocks(
        afterByteOffset offset: Int64,
        fileSize: Int64,
        count: Int = 2
    ) -> [Int] {
        let total = blockCount(fileSize: fileSize)
        guard total > 0, count > 0, offset < fileSize else { return [] }
        let center = Int(max(0, offset) / blockByteCount)
        let lower = center + 1
        guard lower < total else { return [] }
        let upper = min(total - 1, center + count)
        return Array(lower ... upper)
    }

    /// 블록 하나의 바이트 범위입니다. 마지막 블록은 파일 끝에서 잘립니다.
    /// 범위를 벗어난 블록은 빈 범위를 돌려줍니다.
    public static func byteRange(ofBlock block: Int, fileSize: Int64) -> Range<Int64> {
        guard fileSize > 0, block >= 0 else { return 0 ..< 0 }
        guard block < blockCount(fileSize: fileSize) else { return fileSize ..< fileSize }
        let start = Int64(block) * blockByteCount
        return start ..< min(fileSize, start + blockByteCount)
    }
}

/// 동영상 블록 캐시 항목 하나의 메타데이터입니다.
public struct VideoBlockCacheEntry: Codable, Equatable, Sendable {
    public var fileID: String
    public var blockIndex: Int
    public var byteCount: Int64
    public var lastAccessAt: Date
    /// HEAD/TAIL·재생 위치 주변처럼 축출을 마지막까지 미루는 블록인지 여부입니다.
    public var isProtected: Bool

    public init(
        fileID: String,
        blockIndex: Int,
        byteCount: Int64,
        lastAccessAt: Date,
        isProtected: Bool = false
    ) {
        self.fileID = fileID
        self.blockIndex = blockIndex
        self.byteCount = byteCount
        self.lastAccessAt = lastAccessAt
        self.isProtected = isProtected
    }

    public var key: String {
        "\(fileID)#\(blockIndex)"
    }
}

/// 동영상 블록 캐시의 LRU 축출 정책을 담은 값 타입입니다.
///
/// 보호 블록은 비보호 블록이 모두 축출된 뒤에야, 오래된 순으로 축출됩니다.
public struct VideoBlockLRUCache: Sendable {
    public let capacityByteCount: Int64
    public private(set) var entries: [String: VideoBlockCacheEntry]

    public init(capacityByteCount: Int64 = VideoBlockCachePlanner.maxCacheByteCount) {
        self.capacityByteCount = max(0, capacityByteCount)
        entries = [:]
    }

    public var totalByteCount: Int64 {
        entries.values.reduce(0) { $0 + max(0, $1.byteCount) }
    }

    public var count: Int {
        entries.count
    }

    /// 블록을 넣고 상한 초과로 축출된 블록들을 축출 순서대로 돌려줍니다.
    @discardableResult
    public mutating func insert(_ entry: VideoBlockCacheEntry) -> [VideoBlockCacheEntry] {
        entries[entry.key] = entry
        guard totalByteCount > capacityByteCount else { return [] }

        // 비보호 블록을 오래된 순으로 먼저, 그다음 보호 블록을 오래된 순으로 축출합니다.
        let victimsInOrder = entries.values.sorted { lhs, rhs in
            if lhs.isProtected != rhs.isProtected {
                return !lhs.isProtected
            }
            if lhs.lastAccessAt != rhs.lastAccessAt {
                return lhs.lastAccessAt < rhs.lastAccessAt
            }
            return lhs.key < rhs.key
        }

        var evicted: [VideoBlockCacheEntry] = []
        for victim in victimsInOrder {
            if totalByteCount <= capacityByteCount {
                break
            }
            entries[victim.key] = nil
            evicted.append(victim)
        }
        return evicted
    }

    /// 블록 접근을 기록합니다. 캐시에 있으면 `true`입니다.
    @discardableResult
    public mutating func access(fileID: String, blockIndex: Int, at date: Date) -> Bool {
        let key = "\(fileID)#\(blockIndex)"
        guard var entry = entries[key] else { return false }
        entry.lastAccessAt = date
        entries[key] = entry
        return true
    }

    public func contains(fileID: String, blockIndex: Int) -> Bool {
        entries["\(fileID)#\(blockIndex)"] != nil
    }

    /// 특정 파일의 블록을 모두 제거합니다.
    public mutating func remove(fileID: String) {
        entries = entries.filter { $0.value.fileID != fileID }
    }

    public mutating func removeAll() {
        entries.removeAll()
    }
}

// MARK: - 평문 범위 → 암호문 범위

/// 스트림 범위 계산 오류입니다.
public enum StreamRangePlannerError: Error, Equatable, Sendable, LocalizedError {
    case invalidPlainRange
    case cipherSizeTooLarge

    public var errorDescription: String? {
        switch self {
        case .invalidPlainRange:
            "요청한 재생 위치 범위가 올바르지 않아요."
        case .cipherSizeTooLarge:
            "파일이 너무 커서 스트리밍 범위를 계산할 수 없어요."
        }
    }
}

/// 평문 바이트 범위를 원격에서 받아야 할 암호문 바이트 범위로 바꿉니다.
public enum StreamRangePlanner {
    /// 평문 범위를 복호화하는 데 필요한 암호문 범위입니다.
    ///
    /// `VaultCrypt.cipherRange`를 사용하므로 헤더와 청크 인증 태그까지
    /// 포함된 범위가 나옵니다. 평문 범위가 파일 밖이면 오류를 던집니다.
    public static func cipherByteRange(
        plainRange: Range<Int64>,
        cipherSize: Int64
    ) throws -> Range<Int64> {
        guard plainRange.lowerBound >= 0 else {
            throw StreamRangePlannerError.invalidPlainRange
        }
        guard let cipherSizeInt = Int(exactly: cipherSize),
              let plainOffset = Int(exactly: plainRange.lowerBound),
              let plainLength = Int(exactly: plainRange.upperBound - plainRange.lowerBound)
        else {
            throw StreamRangePlannerError.cipherSizeTooLarge
        }
        let range = try VaultCrypt.cipherRange(
            plainOffset: plainOffset,
            plainLength: plainLength,
            cipherSize: cipherSizeInt
        )
        return Int64(range.lowerBound) ..< Int64(range.upperBound)
    }
}

// MARK: - 루프백 스트림 토큰

/// 루프백 스트림 토큰 오류입니다.
public enum LoopbackTokenError: Error, Equatable, Sendable, LocalizedError {
    case invalidRandomByteCount(expected: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case let .invalidRandomByteCount(expected, actual):
            "스트림 토큰을 만들려면 무작위 바이트가 \(expected)개 필요하지만 \(actual)개가 주어졌어요."
        }
    }
}

/// VLCKit 폴백용 `127.0.0.1` 루프백 HTTP 프록시의 세션 토큰 규칙입니다(PRD 5.5).
///
/// 토큰은 256비트 무작위 값을 64자 소문자 hex로 표현하고,
/// 경로는 `/stream/<token>/<파일명>` 형태입니다.
public enum LoopbackStreamToken {
    /// 토큰 원본 무작위 바이트 수(256비트)입니다.
    public static let randomByteCount = 32

    /// 무작위 바이트 32개를 64자 소문자 hex 토큰으로 바꿉니다.
    public static func make(randomBytes: [UInt8]) throws -> String {
        guard randomBytes.count == randomByteCount else {
            throw LoopbackTokenError.invalidRandomByteCount(
                expected: randomByteCount,
                actual: randomBytes.count
            )
        }
        let digits: [Character] = Array("0123456789abcdef")
        var token = ""
        token.reserveCapacity(randomByteCount * 2)
        for byte in randomBytes {
            token.append(digits[Int(byte >> 4)])
            token.append(digits[Int(byte & 0x0F)])
        }
        return token
    }

    /// 상수 시간 비교로 토큰을 검증합니다. 길이가 다르면 즉시 `false`입니다.
    public static func isValid(_ candidate: String, expected: String) -> Bool {
        let candidateBytes = Array(candidate.utf8)
        let expectedBytes = Array(expected.utf8)
        guard candidateBytes.count == expectedBytes.count else { return false }
        var difference: UInt8 = 0
        for index in candidateBytes.indices {
            difference |= candidateBytes[index] ^ expectedBytes[index]
        }
        return difference == 0
    }

    /// 토큰과 파일명으로 스트림 경로를 만듭니다. 파일명은 퍼센트 인코딩됩니다.
    public static func path(token: String, fileName: String) -> String {
        "/stream/\(token)/\(percentEncoded(fileName))"
    }

    /// 스트림 경로에서 토큰과 파일명을 꺼냅니다. 형식이 틀리면 `nil`입니다.
    ///
    /// 토큰은 64자 소문자 hex여야 하고, 파일명은 퍼센트 디코딩됩니다.
    /// 토큰의 실제 일치 여부는 `isValid`로 따로 검증하세요.
    public static func parse(path: String) -> (token: String, fileName: String)? {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        // ["", "stream", token, fileName] 형태여야 합니다.
        guard segments.count == 4, segments[0].isEmpty, segments[1] == "stream" else {
            return nil
        }
        let token = String(segments[2])
        guard isTokenFormat(token), !segments[3].isEmpty,
              let fileName = percentDecoded(String(segments[3])), !fileName.isEmpty
        else {
            return nil
        }
        return (token: token, fileName: fileName)
    }

    private static func isTokenFormat(_ token: String) -> Bool {
        token.count == randomByteCount * 2
            && token.allSatisfy { $0.isNumber || ("a" ... "f").contains($0) }
    }

    private static func percentEncoded(_ value: String) -> String {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        let digits: [Character] = Array("0123456789ABCDEF")
        var encoded = ""
        for byte in value.utf8 {
            if unreserved.contains(byte) {
                encoded.append(Character(UnicodeScalar(byte)))
            } else {
                encoded.append("%")
                encoded.append(digits[Int(byte >> 4)])
                encoded.append(digits[Int(byte & 0x0F)])
            }
        }
        return encoded
    }

    private static func percentDecoded(_ value: String) -> String? {
        let bytes = Array(value.utf8)
        var decoded: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%") {
                guard index + 2 < bytes.count,
                      let high = hexValue(of: bytes[index + 1]),
                      let low = hexValue(of: bytes[index + 2])
                else {
                    return nil
                }
                decoded.append(high << 4 | low)
                index += 3
            } else {
                decoded.append(bytes[index])
                index += 1
            }
        }
        return String(bytes: decoded, encoding: .utf8)
    }

    private static func hexValue(of byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0") ... UInt8(ascii: "9"):
            byte - UInt8(ascii: "0")
        case UInt8(ascii: "a") ... UInt8(ascii: "f"):
            byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A") ... UInt8(ascii: "F"):
            byte - UInt8(ascii: "A") + 10
        default:
            nil
        }
    }
}

// MARK: - HTTP Range 헤더 파서

/// 루프백 프록시가 받는 단일 구간 `Range` 헤더 파서입니다.
public enum HTTPRangeParser {
    /// `bytes=a-b`, `bytes=a-`, `bytes=-suffix` 형식을 바이트 범위로 바꿉니다.
    ///
    /// 형식이 틀리거나, 여러 구간이거나, 시작점이 파일 밖이면 `nil`입니다.
    /// 끝점은 파일 끝으로 잘립니다. `nil`이면 전체 응답(200)으로 처리하세요.
    public static func parse(header: String?, totalSize: Int64) -> Range<Int64>? {
        guard let header, totalSize > 0 else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = trimmed.dropFirst("bytes=".count)
        guard !spec.contains(",") else { return nil }

        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let startText = parts[0].trimmingCharacters(in: .whitespaces)
        let endText = parts[1].trimmingCharacters(in: .whitespaces)

        if startText.isEmpty {
            // 접미 구간: 마지막 suffix 바이트입니다.
            guard let suffix = parseNonNegative(endText), suffix > 0 else { return nil }
            return max(0, totalSize - suffix) ..< totalSize
        }

        guard let start = parseNonNegative(startText), start < totalSize else { return nil }
        if endText.isEmpty {
            return start ..< totalSize
        }
        guard let end = parseNonNegative(endText), end >= start else { return nil }
        return start ..< (min(end, totalSize - 1) + 1)
    }

    private static func parseNonNegative(_ text: String) -> Int64? {
        guard !text.isEmpty, text.allSatisfy({ $0.isNumber && $0.isASCII }) else { return nil }
        return Int64(text)
    }
}
