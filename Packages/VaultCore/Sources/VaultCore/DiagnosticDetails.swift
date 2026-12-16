import Foundation

/// 오류에서 로그에 남겨도 되는 부분만 뽑습니다(이슈 #28).
public enum ErrorDiagnostics {
    /// 열거형 오류의 케이스 이름과 정수 값입니다(예: `unexpectedStatus(-25300)`).
    ///
    /// 딸린 글자에는 파일 이름이나 경로가 들어 있을 수 있어 넣지 않습니다.
    public static func caseText(_ error: any Error) -> String? {
        let mirror = Mirror(reflecting: error)
        guard mirror.displayStyle == .enum else {
            return nil
        }
        guard let payload = mirror.children.first else {
            return identifier(String(describing: error))
        }
        guard let name = payload.label else {
            return nil
        }
        let numbers = integers(in: payload.value)
        return numbers.isEmpty ? name : "\(name)(\(numbers.joined(separator: ", ")))"
    }

    /// `invalid_grant` 같은 짧은 식별자만 통과시킵니다.
    public static func identifier(_ text: String) -> String? {
        let isIdentifier = !text.isEmpty && text.count <= 60
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        return isIdentifier ? text : nil
    }

    /// iOS가 알려 준 종료 사유에서 영역과 코드만 남깁니다. 설명 글에는 경로가 섞일 수 있습니다.
    public static func terminationCode(_ reason: String) -> String? {
        reason.range(
            of: #"Namespace [A-Za-z]+, Code (0x)?[0-9A-Fa-f]+"#,
            options: .regularExpression
        ).map { String(reason[$0]) }
    }

    private static func integers(in value: Any) -> [String] {
        if let number = value as? any FixedWidthInteger {
            return [String(describing: number)]
        }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .tuple else {
            return []
        }
        return mirror.children.compactMap { ($0.value as? any FixedWidthInteger).map { String(describing: $0) } }
    }
}

/// 같은 실패가 쏟아져도 다른 기록이 밀려나지 않게 1, 2, 4, 8…번째만 남기게 합니다.
public struct RepeatedLogGate: Sendable {
    private var counts: [String: Int] = [:]

    public init() {}

    /// 남길 차례면 지금까지의 횟수를, 아니면 `nil`을 돌려줍니다.
    public mutating func countToLog(_ key: String) -> Int? {
        let count = counts[key, default: 0] + 1
        counts[key] = count
        return count.nonzeroBitCount == 1 ? count : nil
    }
}

/// 앱이 마지막으로 있던 상태입니다. 다음 실행에서 이전 실행이 어떻게 끝났는지 구분합니다.
public enum AppRunState: String, Sendable {
    case launching
    case foreground
    case background
    case terminated

    /// 앞 화면에 있거나 켜지던 중에 끝났으면 크래시나 강제 종료를 의심합니다.
    public var endedAbnormally: Bool {
        self == .launching || self == .foreground
    }

    public var previousRunText: String {
        switch self {
        case .launching:
            "켜지는 중에 끝남 (비정상 종료 의심)"
        case .foreground:
            "앞 화면에서 쓰는 중에 끝남 (비정상 종료 의심)"
        case .background:
            "뒤로 간 다음 끝남 (사용자가 닫았거나 iOS가 정리)"
        case .terminated:
            "종료 알림을 받고 끝남 (정상)"
        }
    }
}

public extension TransferQueueSnapshot {
    /// 상태별 개수입니다. 제목·이름·경로는 넣지 않습니다.
    var diagnosticText: String {
        let items = batches.flatMap(\.items)
        let text = "묶음 \(batches.count)개\(Self.tally(batches.map(\.state.koreanTitle)))"
            + ", 항목 \(items.count)개\(Self.tally(items.map(\.state.koreanTitle)))"
        return isPaused ? text + ", 전체 일시정지" : text
    }

    private static func tally(_ titles: [String]) -> String {
        guard !titles.isEmpty else {
            return ""
        }
        let counts = Dictionary(titles.map { ($0, 1) }, uniquingKeysWith: +)
        return " (" + counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")"
    }
}

public extension VaultNameIndex {
    /// 색인 단계, 항목 수, 마지막으로 맞춘 시각입니다.
    func diagnosticText(isSyncing: Bool) -> String {
        let pending = (try? database.query("SELECT COUNT(*) FROM pending_folders"))?.first?.first?.integerValue
        return [
            status.koreanTitle,
            isSyncing ? "지금 맞추는 중" : "맞추기 쉬는 중",
            "항목 \((try? itemCount()).map { "\($0)개" } ?? "알 수 없음")",
            "읽을 폴더 \(pending.map { "\($0)개" } ?? "알 수 없음")",
            "마지막 맞춤 \(indexAsOf.map { $0.formatted(.iso8601) } ?? "없음")",
            "검색 방식 \(backend.koreanTitle)",
        ].joined(separator: ", ")
    }
}
