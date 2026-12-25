import CSQLite
import Foundation

public struct DatabaseError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public var description: String { "SQLite \(code): \(message)" }
}

enum SQLValue: Equatable {
    case null, integer(Int64), real(Double), text(String)
}

/// Minimal SQLite access. One connection, serialised by a recursive lock.
final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else { throw error() }
        sqlite3_busy_timeout(handle, 5000)
        try run("PRAGMA foreign_keys = ON")
        _ = try rows("PRAGMA journal_mode = WAL")
        try run("PRAGMA synchronous = NORMAL")
    }

    deinit { sqlite3_close_v2(handle) }

    private func error() -> DatabaseError {
        DatabaseError(code: sqlite3_errcode(handle), message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open")
    }

    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    func run(_ sql: String, _ values: [SQLValue] = []) throws { _ = try rows(sql, values) }

    /// Rows come back as JSON-compatible dictionaries. The declared column type
    /// (BOOLEAN, JSON) restores types SQLite itself does not have.
    func rows(_ sql: String, _ values: [SQLValue] = []) throws -> [[String: Any]] {
        try locked {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw error() }
            defer { sqlite3_finalize(statement) }
            for (index, value) in values.enumerated() {
                let position = Int32(index + 1)
                switch value {
                case .null: sqlite3_bind_null(statement, position)
                case .integer(let number): sqlite3_bind_int64(statement, position, number)
                case .real(let number): sqlite3_bind_double(statement, position, number)
                case .text(let text): sqlite3_bind_text(statement, position, text, -1, Self.transient)
                }
            }
            var output: [[String: Any]] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: output.append(row(statement))
                case SQLITE_DONE: return output
                default: throw error()
                }
            }
        }
    }

    private func row(_ statement: OpaquePointer?) -> [String: Any] {
        var row: [String: Any] = [:]
        for column in 0..<sqlite3_column_count(statement) {
            let name = String(cString: sqlite3_column_name(statement, column))
            let declared = sqlite3_column_decltype(statement, column).map { String(cString: $0).uppercased() } ?? ""
            switch sqlite3_column_type(statement, column) {
            case SQLITE_INTEGER:
                let value = sqlite3_column_int64(statement, column)
                row[name] = declared == "BOOLEAN" ? (value != 0) as Any : value as Any
            case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, column)
            case SQLITE_TEXT:
                let text = String(cString: sqlite3_column_text(statement, column))
                if declared == "JSON", let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) {
                    row[name] = json
                } else { row[name] = text }
            default: break
            }
        }
        return row
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try locked {
            if sqlite3_get_autocommit(handle) == 0 { return try body() } // already inside one
            try run("BEGIN IMMEDIATE")
            do {
                let result = try body()
                try run("COMMIT")
                return result
            } catch {
                try? run("ROLLBACK")
                throw error
            }
        }
    }

    // MARK: Codable rows

    func save<T: Encodable>(_ value: T, in table: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let object = try JSONSerialization.jsonObject(with: encoder.encode(value)) as? [String: Any] else { return }
        // Absent optionals must overwrite old values, so every column is listed.
        let columns = try rows("PRAGMA table_info(\(table))").compactMap { $0["name"] as? String }
        let values = try columns.map { try Self.sqlValue(object[$0]) }
        let updates = columns.filter { $0 != "id" }.map { "\"\($0)\" = excluded.\"\($0)\"" }.joined(separator: ", ")
        // An upsert, not INSERT OR REPLACE: replacing would delete the row and cascade to its children.
        try run("""
            INSERT INTO \(table) (\(columns.map { "\"\($0)\"" }.joined(separator: ", ")))
            VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))
            ON CONFLICT(id) DO UPDATE SET \(updates)
            """, values)
    }

    func fetch<T: Decodable>(_ type: T.Type, _ sql: String, _ values: [SQLValue] = []) throws -> [T] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let data = try JSONSerialization.data(withJSONObject: rows(sql, values))
        return try decoder.decode([T].self, from: data)
    }

    private static func sqlValue(_ value: Any?) throws -> SQLValue {
        switch value {
        case nil, is NSNull: return .null
        case let text as String: return .text(text)
        case let number as NSNumber:
            let double = number.doubleValue
            return double.rounded() == double && abs(double) < 9e15 ? .integer(number.int64Value) : .real(double)
        case let other?:
            return .text(String(decoding: try JSONSerialization.data(withJSONObject: other, options: [.sortedKeys]), as: UTF8.self))
        }
    }
}
