import Foundation
import VaultCrypto

/// 로컬 이름 색인 상태입니다. (PRD 5.3)
public enum NameIndexStatus: String, CaseIterable, Codable, Equatable, Sendable {
    case none
    case building
    case ready
    case failed

    public var koreanTitle: String {
        switch self {
        case .none: "색인 없음"
        case .building: "색인 만드는 중"
        case .ready: "색인 준비됨"
        case .failed: "색인 실패"
        }
    }
}

/// 실제 검색 백엔드입니다. FTS5를 쓸 수 없는 SQLite에서는 LIKE로 폴백합니다.
public enum NameIndexBackend: String, Equatable, Sendable {
    case fts5
    case likeFallback

    public var koreanTitle: String {
        switch self {
        case .fts5: "FTS5"
        case .likeFallback: "기본 검색"
        }
    }
}

/// 검색 범위입니다. 폴더 범위 칩(Scope Chip)과 대응합니다.
public enum VaultSearchScope: Equatable, Sendable {
    case entireVault
    /// 지정한 폴더와 그 하위 전체로 한정합니다.
    case folder(path: String)

    public var koreanTitle: String {
        switch self {
        case .entireVault:
            "전체 보관함"
        case let .folder(path):
            VaultPath.lastComponent(of: path)
        }
    }

    /// 항목 경로가 범위에 들어가는지 판정합니다.
    public func contains(itemPath: String) -> Bool {
        switch self {
        case .entireVault:
            return true
        case let .folder(path):
            let scopePath = VaultPath.normalized(path)
            let normalized = VaultPath.normalized(itemPath)
            return scopePath == VaultPath.root
                || normalized == scopePath
                || normalized.hasPrefix(scopePath + "/")
        }
    }
}

/// 검색 결과에서 원본 폴더로 점프할 때 필요한 정보입니다.
public struct SearchJumpTarget: Equatable, Sendable {
    public var itemID: String
    /// 항목이 있는 원본 폴더 경로입니다.
    public var folderPath: String
    /// 점프 후 하이라이트 선택할 항목 이름입니다.
    public var itemName: String

    public init(itemID: String, folderPath: String, itemName: String) {
        self.itemID = itemID
        self.folderPath = VaultPath.normalized(folderPath)
        self.itemName = VaultNameNormalizer().normalizedName(itemName)
    }
}

/// 검색 결과 한 건입니다.
public struct VaultSearchResult: Equatable, Identifiable, Sendable {
    public var item: VaultBrowserItem
    /// 이름 안에서 검색어가 처음 나타나는 위치(문자 오프셋)입니다. 정렬용입니다.
    public var matchOffset: Int

    public var id: String {
        item.id
    }

    public init(item: VaultBrowserItem, matchOffset: Int = 0) {
        self.item = item
        self.matchOffset = matchOffset
    }

    /// 원본 폴더 점프 대상입니다.
    public var jumpTarget: SearchJumpTarget {
        SearchJumpTarget(
            itemID: item.id,
            folderPath: VaultPath.parent(of: item.path),
            itemName: item.name
        )
    }
}

/// 색인 증분 갱신 단위입니다. Drive Changes API 응답을 이 형태로 바꿔 넣습니다.
public enum NameIndexChange: Equatable, Sendable {
    case upsert(VaultBrowserItem)
    case removed(itemID: String)
}

/// 이름 색인 오류입니다. 메시지에 파일 ID나 경로 원문을 담지 않습니다.
public enum NameIndexError: Error, Equatable, Sendable, LocalizedError {
    case databaseUnavailable
    case queryFailed
    case invalidQuery

    public var errorDescription: String? {
        switch self {
        case .databaseUnavailable:
            "검색 색인을 열 수 없어요. 색인을 다시 만들어 보세요."
        case .queryFailed:
            "검색 중 문제가 생겼어요. 색인을 다시 만들어 보세요."
        case .invalidQuery:
            "검색어를 입력해 주세요."
        }
    }
}

/// FTS5에 넣을 검색 텍스트를 만드는 토크나이저입니다.
///
/// 실측 결과(개발 노트 M4): `unicode61`은 한글 단어를 통째로 토큰화해
/// "한글문서보고서"에서 "문서"를 찾지 못하고, `trigram`은 3글자 미만
/// 검색어("여행", "문서")를 아예 찾지 못합니다. 그래서 이름의 각
/// 영숫자 런(run)을 1글자+2글자(바이그램) 토큰으로 풀어 색인하고,
/// 검색어도 같은 방식으로 바꿔 AND 질의합니다. 바이그램이 떨어져 있어
/// 생기는 거짓 양성은 Swift 후필터(부분 문자열 검사)로 제거합니다.
public enum SearchTextTokenizer {
    /// 색인용 토큰 문자열입니다. 이름은 NFC + 소문자로 정규화됩니다.
    public static func indexText(forName name: String) -> String {
        tokens(for: name).joined(separator: " ")
    }

    /// 검색어 한 개를 FTS5 MATCH 식으로 바꿉니다. 토큰이 없으면 `nil`입니다.
    public static func matchExpression(forQuery query: String) -> String? {
        let terms = queryTerms(query)
        guard !terms.isEmpty else {
            return nil
        }
        var parts: [String] = []
        for term in terms {
            for run in alphanumericRuns(term) {
                if run.count == 1 {
                    parts.append(quoted(run))
                } else {
                    for index in 0 ..< (run.count - 1) {
                        let start = run.index(run.startIndex, offsetBy: index)
                        let end = run.index(start, offsetBy: 2)
                        parts.append(quoted(String(run[start ..< end])))
                    }
                }
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " AND ")
    }

    /// 공백으로 나눈 검색어 목록입니다. NFC + 소문자, 빈 검색어는 제외합니다.
    public static func queryTerms(_ query: String) -> [String] {
        VaultNameNormalizer().normalizedName(query)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// 후필터: 이름이 모든 검색어를 부분 문자열로 포함하는지 검사합니다.
    /// 돌려주는 값은 첫 검색어의 문자 오프셋이며, 불일치면 `nil`입니다.
    public static func matchOffset(name: String, query: String) -> Int? {
        let normalizedName = VaultNameNormalizer().normalizedName(name).lowercased()
        let terms = queryTerms(query)
        guard !terms.isEmpty else {
            return nil
        }
        var firstOffset: Int?
        for term in terms {
            guard let range = normalizedName.range(of: term) else {
                return nil
            }
            if firstOffset == nil {
                firstOffset = normalizedName.distance(
                    from: normalizedName.startIndex,
                    to: range.lowerBound
                )
            }
        }
        return firstOffset
    }

    static func tokens(for name: String) -> [String] {
        var result: [String] = []
        for run in alphanumericRuns(name) {
            result.append(contentsOf: run.map(String.init))
            if run.count > 1 {
                for index in 0 ..< (run.count - 1) {
                    let start = run.index(run.startIndex, offsetBy: index)
                    let end = run.index(start, offsetBy: 2)
                    result.append(String(run[start ..< end]))
                }
            }
        }
        return result
    }

    /// 문자/숫자 연속 구간만 뽑습니다. 확장자 점, 공백, 기호는 경계입니다.
    static func alphanumericRuns(_ text: String) -> [String] {
        let normalized = VaultNameNormalizer().normalizedName(text).lowercased()
        var runs: [String] = []
        var current = ""
        for character in normalized {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if !current.isEmpty {
                runs.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            runs.append(current)
        }
        return runs
    }

    private static func quoted(_ token: String) -> String {
        "\"" + token.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
