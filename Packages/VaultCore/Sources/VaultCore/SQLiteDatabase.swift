import CSQLite3
import Foundation

/// SQLite C API의 최소 Swift 래퍼입니다. 호출은 `VaultNameIndex` 액터 안에서만
/// 일어나므로 별도 잠금이 필요 없습니다. 오류 메시지에는 SQL 원문이나
/// 바인딩 값(파일명 등)을 담지 않습니다.
final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(path: String) throws {
        var opened: OpaquePointer?
        let flags = CV_SQLITE_OPEN_READWRITE | CV_SQLITE_OPEN_CREATE | CV_SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(path, &opened, flags, nil)
        guard result == CV_SQLITE_OK, let opened else {
            if let opened {
                _ = sqlite3_close_v2(opened)
            }
            throw NameIndexError.databaseUnavailable
        }
        handle = opened
    }

    deinit {
        if let handle {
            _ = sqlite3_close_v2(handle)
        }
    }

    static var libraryVersion: String {
        guard let version = sqlite3_libversion() else {
            return "unknown"
        }
        return String(cString: version)
    }

    /// 컴파일 옵션으로 FTS5 포함 여부를 확인합니다. 최종 판정은 실제
    /// 가상 테이블 생성 성공 여부로 하며, 이 값은 진단용입니다.
    static var compileOptionIncludesFTS5: Bool {
        sqlite3_compileoption_used("ENABLE_FTS5") != 0
    }

    func execute(_ sql: String) throws {
        guard let handle else {
            throw NameIndexError.databaseUnavailable
        }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if let errorMessage {
            sqlite3_free(errorMessage)
        }
        guard result == CV_SQLITE_OK else {
            throw NameIndexError.queryFailed
        }
    }

    /// 결과를 무시하고 성공 여부만 돌려줍니다. PRAGMA·FTS5 탐지용입니다.
    @discardableResult
    func executeIgnoringFailure(_ sql: String) -> Bool {
        (try? execute(sql)) != nil
    }

    func query(
        _ sql: String,
        bindings: [SQLiteValue] = []
    ) throws -> [[SQLiteValue]] {
        guard let handle else {
            throw NameIndexError.databaseUnavailable
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == CV_SQLITE_OK,
              let statement
        else {
            throw NameIndexError.queryFailed
        }
        defer { _ = sqlite3_finalize(statement) }
        try bind(bindings, to: statement)
        return try readRows(from: statement)
    }

    private func bind(_ bindings: [SQLiteValue], to statement: OpaquePointer) throws {
        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32 = switch value {
            case let .text(text):
                text.withCString { pointer in
                    cv_sqlite_bind_text_transient(
                        statement,
                        index,
                        pointer,
                        Int32(text.utf8.count)
                    )
                }
            case let .integer(number):
                sqlite3_bind_int64(statement, index, number)
            case let .real(number):
                sqlite3_bind_double(statement, index, number)
            case .null:
                sqlite3_bind_null(statement, index)
            }
            guard result == CV_SQLITE_OK else {
                throw NameIndexError.queryFailed
            }
        }
    }

    private func readRows(from statement: OpaquePointer) throws -> [[SQLiteValue]] {
        var rows: [[SQLiteValue]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == CV_SQLITE_DONE {
                break
            }
            guard step == CV_SQLITE_ROW else {
                throw NameIndexError.queryFailed
            }
            rows.append(readRow(from: statement))
        }
        return rows
    }

    private func readRow(from statement: OpaquePointer) -> [SQLiteValue] {
        let columnCount = sqlite3_column_count(statement)
        var row: [SQLiteValue] = []
        row.reserveCapacity(Int(columnCount))
        for column in 0 ..< columnCount {
            // SQLITE_NULL = 5, SQLITE_INTEGER = 1, SQLITE_FLOAT = 2
            switch sqlite3_column_type(statement, column) {
            case 5:
                row.append(.null)
            case 1:
                row.append(.integer(sqlite3_column_int64(statement, column)))
            case 2:
                row.append(.real(sqlite3_column_double(statement, column)))
            default:
                if let pointer = cv_sqlite_column_text(statement, column) {
                    row.append(.text(String(cString: pointer)))
                } else {
                    row.append(.null)
                }
            }
        }
        return row
    }
}

enum SQLiteValue: Equatable {
    case text(String)
    case integer(Int64)
    case real(Double)
    case null

    var textValue: String? {
        if case let .text(value) = self {
            return value
        }
        return nil
    }

    var integerValue: Int64? {
        if case let .integer(value) = self {
            return value
        }
        return nil
    }

    var realValue: Double? {
        switch self {
        case let .real(value):
            value
        case let .integer(value):
            Double(value)
        default:
            nil
        }
    }
}
