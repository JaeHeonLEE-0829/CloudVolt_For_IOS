// swiftlint:disable cyclomatic_complexity type_body_length optional_data_string_conversion
import Foundation

/// 아카이브 파일명 인코딩 선택지. VaultCore 타입과 충돌을 피하기 위해
/// VaultArchive 자체 타입을 쓴다.
public enum ArchiveNameEncodingChoice: String, CaseIterable, Equatable, Sendable {
    /// UTF-8 플래그/유효성을 먼저 보고, 아니면 CP949와 ShiftJIS 중
    /// 휴리스틱 점수가 높은 쪽을 고른다.
    case auto
    case utf8
    case cp949
    case shiftJIS
}

/// 파일명 바이트 디코더 경계. 향후 인코딩 추가 시 이 프로토콜 뒤에 붙인다.
public protocol ArchiveNameDecoding: Sendable {
    /// 엄격 디코딩. 유효하지 않은 바이트가 있으면
    /// `ArchiveError.invalidNameEncoding`을 던진다.
    func decode(bytes: [UInt8]) throws -> String
}

public struct UTF8NameDecoder: ArchiveNameDecoding {
    public init() {}
    public func decode(bytes: [UInt8]) throws -> String {
        guard let string = String(bytes: bytes, encoding: .utf8) else {
            throw ArchiveError.invalidNameEncoding
        }
        return string
    }
}

/// CP949(통합 완성형, UHC) 디코더.
///
/// Linux Foundation은 CP949/ShiftJIS를 디코딩하지 못하므로(실측: nil 반환),
/// iOS와 Linux에서 동작을 일치시키기 위해 매핑 테이블을 소스에 내장한다.
/// 테이블은 Python 3.12 표준 코덱(cp949/cp932)으로 생성한
/// (선행, 후행) 순서의 유니코드 코드포인트를 델타 인코딩 후 DEFLATE로
/// 압축하고 base64로 담은 것이며, 첫 사용 시 자체 `Inflate`로 푼다.
public struct CP949NameDecoder: ArchiveNameDecoding {
    public init() {}
    public func decode(bytes: [UInt8]) throws -> String {
        try LegacyEncodingTables.decodeCP949(bytes: bytes)
    }
}

/// ShiftJIS(CP932 호환) 디코더. 테이블 내장 이유는 `CP949NameDecoder` 참조.
/// 반각 가타카나(0xA1-0xDF)와 CP932 확장(NEC 특수문자 등)을 포함한다.
public struct ShiftJISNameDecoder: ArchiveNameDecoding {
    public init() {}
    public func decode(bytes: [UInt8]) throws -> String {
        try LegacyEncodingTables.decodeShiftJIS(bytes: bytes)
    }
}

public enum ArchiveNameDecoder {
    /// 파일명 바이트를 디코딩한다.
    ///
    /// - Parameter hasUTF8Flag: ZIP 일반 목적 비트 11(UTF-8 플래그).
    /// - 정책: 명시 인코딩은 엄격하게 검사해 실패 시 오류를 던진다.
    ///   `auto`는 목록 표시를 막지 않기 위해 어느 인코딩으로도 읽을 수
    ///   없으면 대체 문자(U+FFFD)를 쓴 손실 디코딩으로 폴백한다.
    public static func decode(
        bytes: [UInt8],
        choice: ArchiveNameEncodingChoice,
        hasUTF8Flag: Bool = false
    ) throws -> String {
        switch choice {
        case .utf8:
            try UTF8NameDecoder().decode(bytes: bytes)
        case .cp949:
            try CP949NameDecoder().decode(bytes: bytes)
        case .shiftJIS:
            try ShiftJISNameDecoder().decode(bytes: bytes)
        case .auto:
            decodeAuto(bytes: bytes, hasUTF8Flag: hasUTF8Flag)
        }
    }

    static func decodeAuto(bytes: [UInt8], hasUTF8Flag: Bool) -> String {
        if hasUTF8Flag, let string = String(bytes: bytes, encoding: .utf8) {
            return string
        }
        // 순수 ASCII는 모든 인코딩에서 같다.
        if bytes.allSatisfy({ $0 < 0x80 }) {
            return String(decoding: bytes, as: UTF8.self)
        }
        if let string = String(bytes: bytes, encoding: .utf8) {
            return string
        }
        let cp949 = try? CP949NameDecoder().decode(bytes: bytes)
        let shiftJIS = try? ShiftJISNameDecoder().decode(bytes: bytes)
        switch (cp949, shiftJIS) {
        case (let korean?, nil):
            return korean
        case (nil, let japanese?):
            return japanese
        case let (korean?, japanese?):
            // 한글 음절이 많으면 CP949, 가나(히라가나/전각 가타카나)가
            // 많으면 ShiftJIS를 선호한다. 반각 가타카나는 한국어 바이트를
            // ShiftJIS로 잘못 읽을 때 흔히 나타나므로 감점한다.
            return score(korean) >= score(japanese) ? korean : japanese
        case (nil, nil):
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    private static func score(_ string: String) -> Int {
        var total = 0
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0xAC00 ... 0xD7A3: // 한글 음절
                total += 3
            case 0x3040 ... 0x30FF: // 히라가나/전각 가타카나
                total += 4
            case 0x4E00 ... 0x9FFF: // 한자
                total += 1
            case 0xFF61 ... 0xFF9F: // 반각 가타카나
                total -= 2
            case 0xE000 ... 0xF8FF: // 사설 영역
                total -= 3
            case 0x00 ... 0x1F, 0x7F ... 0x9F: // 제어 문자
                total -= 3
            default:
                break
            }
        }
        return total
    }
}

/// CP949/CP932 매핑 테이블 저장소.
///
/// 인코딩 방식: (선행 바이트, 후행 바이트) 이중 루프 순서로
/// 코드포인트(미매핑은 0)를 나열하고, 직전 값과의 델타(mod 65536)를
/// 리틀엔디언 UInt16으로 쓴 뒤 raw DEFLATE(level 9) + base64로 담았다.
/// 생성 스크립트 개요는 위 `CP949NameDecoder` 주석 참조.
enum LegacyEncodingTables {
    // CP949: 선행 0x81-0xFE(126) × 후행 0x41-0x7E,0x81-0xFE(188) = 23688개
    private static let cp949Table: [UInt16] = loadTable(
        base64: cp949Base64, expectedCount: 23_688
    )
    // CP932: 선행 0x81-0x9F,0xE0-0xFC(60) × 후행 0x40-0x7E,0x80-0xFC(188) = 11280개
    private static let shiftJISTable: [UInt16] = loadTable(
        base64: shiftJISBase64, expectedCount: 11_280
    )

    private static func loadTable(base64: String, expectedCount: Int) -> [UInt16] {
        guard let compressed = Data(base64Encoded: base64),
              let raw = try? Inflate.decompress(
                  compressed, maxOutputBytes: expectedCount * 2
              ),
              raw.count == expectedCount * 2
        else {
            // 내장 테이블이 깨진 경우에만 도달한다. 디코딩 시 오류로 드러난다.
            return []
        }
        var values: [UInt16] = []
        values.reserveCapacity(expectedCount)
        var current: UInt16 = 0
        let bytes = [UInt8](raw)
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let delta = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
            current = current &+ delta
            values.append(current)
        }
        return values
    }

    static func decodeCP949(bytes: [UInt8]) throws -> String {
        guard !cp949Table.isEmpty else { throw ArchiveError.invalidNameEncoding }
        var scalars: [Unicode.Scalar] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte < 0x80 {
                scalars.append(Unicode.Scalar(byte))
                index += 1
                continue
            }
            guard (0x81 ... 0xFE).contains(byte), index + 1 < bytes.count else {
                throw ArchiveError.invalidNameEncoding
            }
            let trail = bytes[index + 1]
            let trailIndex: Int
            switch trail {
            case 0x41 ... 0x7E:
                trailIndex = Int(trail - 0x41)
            case 0x81 ... 0xFE:
                trailIndex = 62 + Int(trail - 0x81)
            default:
                throw ArchiveError.invalidNameEncoding
            }
            let value = cp949Table[Int(byte - 0x81) * 188 + trailIndex]
            guard value != 0, let scalar = Unicode.Scalar(UInt32(value)) else {
                throw ArchiveError.invalidNameEncoding
            }
            scalars.append(scalar)
            index += 2
        }
        return String(String.UnicodeScalarView(scalars))
    }

    /// CP949로 적을 수 없는 글자가 있으면 nil.
    static func encodeCP949(_ text: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.isASCII {
                bytes.append(UInt8(scalar.value))
            } else if let value = UInt16(exactly: scalar.value), let index = cp949Table.firstIndex(of: value) {
                let trail = UInt8(index % 188)
                bytes.append(UInt8(0x81 + index / 188))
                bytes.append(trail < 62 ? 0x41 + trail : 0x81 + (trail - 62))
            } else {
                return nil
            }
        }
        return bytes
    }

    static func decodeShiftJIS(bytes: [UInt8]) throws -> String {
        guard !shiftJISTable.isEmpty else { throw ArchiveError.invalidNameEncoding }
        var scalars: [Unicode.Scalar] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            switch byte {
            case 0x00 ... 0x7F:
                scalars.append(Unicode.Scalar(byte))
                index += 1
            case 0x80:
                scalars.append(Unicode.Scalar(0x0080)!)
                index += 1
            case 0xA1 ... 0xDF:
                // 반각 가타카나 U+FF61-U+FF9F
                scalars.append(Unicode.Scalar(0xFF61 + UInt32(byte - 0xA1))!)
                index += 1
            case 0x81 ... 0x9F, 0xE0 ... 0xFC:
                guard index + 1 < bytes.count else {
                    throw ArchiveError.invalidNameEncoding
                }
                let trail = bytes[index + 1]
                let trailIndex: Int
                switch trail {
                case 0x40 ... 0x7E:
                    trailIndex = Int(trail - 0x40)
                case 0x80 ... 0xFC:
                    trailIndex = 63 + Int(trail - 0x80)
                default:
                    throw ArchiveError.invalidNameEncoding
                }
                let leadIndex = byte <= 0x9F
                    ? Int(byte - 0x81)
                    : 31 + Int(byte - 0xE0)
                let value = shiftJISTable[leadIndex * 188 + trailIndex]
                guard value != 0, let scalar = Unicode.Scalar(UInt32(value)) else {
                    throw ArchiveError.invalidNameEncoding
                }
                scalars.append(scalar)
                index += 2
            default:
                throw ArchiveError.invalidNameEncoding
            }
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static let cp949Base64 =
        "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" +
        "2z9cSOSPvGBOOjvel3q5+FYvJ1etv4TZJ+nXnfBdm2T/v2vLfC9Gb2g9pCNFaC0SzyM1kFAKT8RHLbVZet1HGo9hmKA9P7QErrDv" +
        "ifhaKgO1X1/usejwYrWFDdR/MUdL7rTQggmvwWdM5wGDDXD3P4MmRyUtdPK7zmQnn06hYOn/G/mVbdBGm91jTIdvZzBNtduv8xXf" +
        "S+tx586aujKPcEMnX/Bs9uKa5145LyuWMueXml7tEGCAe9+zpmfWxujkZ5zNXhR4prWRnNut5Cvr6pz+1yW3DOe6PzXt/G2+p7YV" +
        "e0yUL2sgv/ms6V68ogHukWcz427Gz59LJ//k7O/HeAmtPrYjIJe0QpRstQga+KzVSJ9PSnZYqdur1O3VwBWtGXyR/kS4JXnDD9Kf" +
        "HGIkKy6TbHqCV0jwlOYGqwfEgP8Y/hljlyHXweSXIsr0qPxqKb184SjTI+AwnXztqOxF6m7eCe/jXkyzcIfbOptrjL0UguOJe6tJ" +
        "3EViY4ltRWPrjymyZQz2xqbsXfBiuYU0yxK/N4BX2ieJn9whWteihHR2Cq+1PFjCM22Fc5nh3j/K9HqHUQa4z4rKOt7JWyed/Poo" +
        "U0bLyP7ScriuHQfXf5bE6J9VJdaxRDsGvLX5YSY80Ib87Fry92xvq7emy4zM1Nc2vRnghOB9m0CgU9Ke3ltN77GzAe53okxf/2E6" +
        "+R9Rv5+xSng/VqqIpLtlJYtBJA6ZkKMI0XaAuVpH6CPh/lO7v/jv4T75N3APzxT3sje/SL9HOCpS+rJmW7I9I7+orNJjsPcvPe5N" +
        "z2W+2mEs5p2nkx96LntZ2p09cgJz6X/BmJ1ZdM70/EFdA9wPnjO9GqSgTv7GuazngY1t63vkHN4oT4P+z3OmZ6TulNTLO5/PamZG" +
        "v/+YTr7q+eytMuwpo9/zn9b6N44T+y0z31ec6Vs6wMPfiJb2ZHj8budNr6edZID75POmZ7y76eRXn89e/W7FkpBjX5HnTa+8cjTo" +
        "773zplfn/yyRJEujf+++o+T3KyVyLu7u0aav9+436G+D6F8zkrTPPlikkx8Qnb18e+8cjPvyaNNr0OoY9PdQtOn57CI6+bgsjFlm" +
        "9aMYb7jyxGfoT2hi9Jq8R9DtSeB0QuL6nZXB+h2fKk+lX+NLLZ+8ziEa5KdpYjuZbi2FpqxhGFaQ8yn1v9+dTV9NiC+ux73ABdPv" +
        "fwvTyde+kL1KpdXxSf0RdD2mBqiKkPo3QzQM1xAN0VAmylvqWiYfQ5ZmbJLOkXRsh3QjRlKtW7JUI8l02YaEI39wylrNi+G+oQa4" +
        "z7tges1ZG5381gvZW63feUuvgQIUT+lrWt1WJo5V0ggoEjGnOsQScBINIj4uUUapk7TSyYiJmCWjzFI0PmnMxJT2yWNFpfdkOYXB" +
        "mYjBaA91ND0vZmuA+7MLpq+4fSymyw3FZFbZ9eutxB3HdNqden2cT7OiSjKxO6KEikuKR0qu0iYGNiwjOUzRYwZ2KZYkWf+5FFul" +
        "hPwp49E8r+m+bU8xPe7NY0yvovDXyQ+OyV4dbsO7yRZBloI6NbC7CXuspM8OBtqXgFey/urtYmobobcrqfFLW/WQ+hkb+u9px6dc" +
        "mkrIhJEonsd0G9vEAPegGJrF+ji95S+ok78RY8odjum3Hvf0lYVp+8pS7HWyDib7OX1WhOh01CpxdJiBRXdIN48SWlgbeAuSYoM4" +
        "g/HWj5Kh7RcN+pDsS87nNr3q6m5RPe5Osaavvh/TyVeNzV4l7qX7mdmBqika+2uLYSVZgKS9qsT5YJU4R0oZ2PMEG+RgYO1d0qAq" +
        "M5hTLI3lS322pFlxNZdpNWcJ7yMMcJ8Ta3r9Qzud/JbYjNDN2jOQzjw0bnPNpG8u6fqbFnFjmAiJyJM0jCZJt80hd6pZQdJov7EZ" +
        "op83NE2b3nam67uNAe7PY02/3+irR5KseDF7T7io8Th9f5PGN69RhEmqanSSasU8rU7yiaOgShk/Q57IZRoVJPWFS8Q82WPwBiOl" +
        "kT67QFFb0+97DvbQ4974oulVmkt18n0uZq+CdNiT1LZWZlD/RdMgnFy/l9zKQWfZmU4bZSmfChiNoki6Gip9HJB0fJpuLJL3qcA1" +
        "3TE/Wme2pmacp7Q0wH3nxYyyKGlrL/QtiunkL178nWdC6duuemp4H0V63ZOliiXt0vD7ZO0TEy2CHjNFKk+ceuwwke8rDSyIKsW/" +
        "0nTWpoCRuZI0UhSWWGWk3Rk/yzHeXY97/kumP9dxv06+waXs5bS1zww1MiOObQaFDMYmOeK01v2W3NLQHzDJJzvoWuitc4cUPpPQ" +
        "xtWIJTPMaxiPUvXXNd3C9Bk+2gD3mZdMv0eohU5+16Xs1TSavUifEUjmdenvU03WNpJpBGTIQ1UpcZihzupxNNR1TMNEjfkXw8hi" +
        "q3nWn4Ob/C4zwP3zJdNz6M+KJMnaXs5ejejnF0mruoZ2gjPCLJJiJUM7oM+x6PmgPvrnUqo19NFo6tlEE1dCUvtcmjJepVJFDLxB" +
        "lJZs1aSjaEy/+3lHET3unpez/hyB5JGZp5MfevlXPiHzkVzyyjADos+jJMeoHik4J0frydxaaVQf0WBWYKpK2IznCDXwrHrPrUhT" +
        "T8+nwyFGbXqdVj0D3EMvm3rnCIEiOvm4y5lXm//qWQ2XXxvPzqR9rgWmumsjGTsRDO+ypAbr8FwGKCuN+M6Mvxt65LS5HAFs1Kbf" +
        "PXi/sMHzCa6Ybh/O6OTLXcnePQbT3xhqeeZo6NHkM6g50TNKPW5cqqtiqeZk6lw9n8FYJWU8uVSZ/oTjtFcRMPXJUMMNcJ97xfS7" +
        "kNvp5DdfyR6fqf82bQY9rY9N1i4Ho4yO6fCRpUSYaCCpHz3zDHQ4dURqmC1Ia8dc0vH3T4qsPB0+9ThYGOD+6orpd8C8dEuStYnL" +
        "ql8wzrGWv0v7PE9qwFyMsxRzIxmEJFapz9GkniNCIl83zJw5pTo2041YQv7GQfKcNE2WghlEuAb5fnna9Y1f3xO9yk2Pe/c44zyI" +
        "ZjIHJunkJ8dl9X4t43eoLPiQ0QxnKfPb5ResUR89MQO9Tj1vErIFqWeBxohnThoZOyMZHGMsa4Ro6v+qgFDaAPfzcan9YlZWPix1" +
        "8i/jslY3kJGfrvXJ2Nrbr3NfCStJLpnEuemtVfLvDhkendPNmqRcpvHREwxisWu86Z7tVCE97hWuZvWOdT2/WKuT73I19dwy5an3" +
        "CXtCP6fGR5lqdrtkyDOETG2RdbpcWOazxC7NL1wio7JLZLJmBpn41HOjBPdrtDsV+n+zFqLnxbTMPeOVCFmqNaeM2OevonuEslmy" +
        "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"
    private static let shiftJISBase64 =
        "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" +
        "Z+ZZwIsMHP50P+3pftr/W/tpTx//cY9/AA=="
}

// swiftlint:enable cyclomatic_complexity type_body_length optional_data_string_conversion
