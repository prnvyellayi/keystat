import Foundation
import SQLite3

public struct DatabaseError: Error, CustomStringConvertible {
    public var message: String
    public var code: Int32
    public var description: String { "SQLite error \(code): \(message)" }
}

public enum SQLValue {
    case int(Int)
    case double(Double)
    case text(String)
}

/// One result row. Columns are read by position.
public struct Row {
    fileprivate let statement: OpaquePointer

    public func int(_ index: Int32) -> Int { Int(sqlite3_column_int64(statement, index)) }
    public func double(_ index: Int32) -> Double { sqlite3_column_double(statement, index) }
    public func text(_ index: Int32) -> String {
        sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }
    public func isNull(_ index: Int32) -> Bool { sqlite3_column_type(statement, index) == SQLITE_NULL }
}

/// A minimal SQLite connection. Not thread-safe: use one per thread.
final class Database {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        guard result == SQLITE_OK else {
            let error = lastError(result)
            sqlite3_close(handle)
            handle = nil
            throw error
        }
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit {
        sqlite3_close(handle)
    }

    private func lastError(_ code: Int32) -> DatabaseError {
        DatabaseError(message: handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "unknown", code: code)
    }

    func execute(_ sql: String) throws {
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw lastError(result) }
    }

    private func prepare(_ sql: String, _ values: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw lastError(result) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let bound: Int32
            switch value {
            case .int(let v): bound = sqlite3_bind_int64(statement, index, Int64(v))
            case .double(let v): bound = sqlite3_bind_double(statement, index, v)
            case .text(let v): bound = sqlite3_bind_text(statement, index, v, -1, Self.transient)
            }
            guard bound == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw lastError(bound)
            }
        }
        return statement
    }

    func run(_ sql: String, _ values: [SQLValue] = []) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else { throw lastError(result) }
    }

    func query<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                rows.append(map(Row(statement: statement)))
            } else if result == SQLITE_DONE {
                return rows
            } else {
                throw lastError(result)
            }
        }
    }

    /// Runs `body` in a write transaction, rolling back if it throws.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
