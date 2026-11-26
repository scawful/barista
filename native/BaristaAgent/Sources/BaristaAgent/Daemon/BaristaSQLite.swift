import Foundation
import SQLite3

public enum BaristaSQLiteError: Error, LocalizedError {
  case cannotOpen(path: String, message: String)
  case prepareFailed(sql: String, message: String)
  case stepFailed(sql: String, message: String)

  public var errorDescription: String? {
    switch self {
    case .cannotOpen(let path, let message):
      return "SQLite open failed (\(path)): \(message)"
    case .prepareFailed(let sql, let message):
      return "SQLite prepare failed (\(sql.prefix(80))): \(message)"
    case .stepFailed(let sql, let message):
      return "SQLite step failed (\(sql.prefix(80))): \(message)"
    }
  }
}

public enum SQLiteValue: Sendable, Equatable {
  case int(Int64)
  case double(Double)
  case text(String)
  case blob(Data)
  case null

  public var stringValue: String? {
    switch self {
    case .text(let s): return s
    case .int(let v): return String(v)
    case .double(let v): return String(v)
    case .blob(let d): return String(data: d, encoding: .utf8)
    case .null: return nil
    }
  }

  public var int64Value: Int64? {
    switch self {
    case .int(let v): return v
    case .double(let v): return Int64(v)
    case .text(let s): return Int64(s)
    case .blob, .null: return nil
    }
  }

  public var intValue: Int? {
    int64Value.map { Int($0) }
  }

  public var doubleValue: Double? {
    switch self {
    case .double(let v): return v
    case .int(let v): return Double(v)
    case .text(let s): return Double(s)
    case .blob, .null: return nil
    }
  }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class BaristaSQLite {
  private var db: OpaquePointer?

  private init(db: OpaquePointer) {
    self.db = db
  }

  deinit {
    if let db {
      sqlite3_close_v2(db)
      self.db = nil
    }
  }

  public static func openReadOnly(path: String, immutable: Bool = false) throws -> BaristaSQLite {
    let urlString = sqliteFileURI(path: path, immutable: immutable)
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
    let rc = sqlite3_open_v2(urlString, &handle, flags, nil)
    if rc != SQLITE_OK {
      let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(rc))
      if let handle { sqlite3_close_v2(handle) }
      throw BaristaSQLiteError.cannotOpen(path: path, message: message)
    }
    guard let valid = handle else {
      throw BaristaSQLiteError.cannotOpen(path: path, message: "nil database handle")
    }
    sqlite3_busy_timeout(valid, 500)
    return BaristaSQLite(db: valid)
  }

  public static func openReadWrite(path: String, create: Bool = false) throws -> BaristaSQLite {
    var handle: OpaquePointer?
    var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
    if create {
      flags |= SQLITE_OPEN_CREATE
    }
    let rc = sqlite3_open_v2(path, &handle, flags, nil)
    if rc != SQLITE_OK {
      let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(rc))
      if let handle { sqlite3_close_v2(handle) }
      throw BaristaSQLiteError.cannotOpen(path: path, message: message)
    }
    guard let valid = handle else {
      throw BaristaSQLiteError.cannotOpen(path: path, message: "nil database handle")
    }
    sqlite3_busy_timeout(valid, 1000)
    return BaristaSQLite(db: valid)
  }

  /// Opens `path` read-only (`?mode=ro`) and runs `sql`, retrying once with `?mode=ro&immutable=1`
  /// if the database has an active WAL/SHM in a location where SQLite cannot open SHM read-only.
  public static func queryReadOnly(
    path: String,
    sql: String,
    bindings: [SQLiteValue] = []
  ) throws -> [[String: SQLiteValue]] {
    do {
      let db = try openReadOnly(path: path, immutable: false)
      return try db.query(sql, bindings: bindings)
    } catch {
      let immutableDB = try openReadOnly(path: path, immutable: true)
      return try immutableDB.query(sql, bindings: bindings)
    }
  }

  public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [[String: SQLiteValue]] {
    let result = try queryRows(sql, bindings: bindings)
    var out: [[String: SQLiteValue]] = []
    out.reserveCapacity(result.rows.count)
    for row in result.rows {
      var dict: [String: SQLiteValue] = [:]
      dict.reserveCapacity(result.columns.count)
      for (idx, name) in result.columns.enumerated() where idx < row.count {
        dict[name] = row[idx]
      }
      out.append(dict)
    }
    return out
  }

  public func queryRows(
    _ sql: String,
    bindings: [SQLiteValue] = []
  ) throws -> (columns: [String], rows: [[SQLiteValue]]) {
    guard let db else {
      throw BaristaSQLiteError.cannotOpen(path: "", message: "database closed")
    }
    var stmt: OpaquePointer?
    if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
      throw BaristaSQLiteError.prepareFailed(sql: sql, message: currentError(db))
    }
    defer {
      if let stmt { sqlite3_finalize(stmt) }
    }
    guard let validStmt = stmt else {
      throw BaristaSQLiteError.prepareFailed(sql: sql, message: "nil statement")
    }
    try bind(bindings, onto: validStmt, sql: sql, db: db)

    let colCount = Int(sqlite3_column_count(validStmt))
    var columns: [String] = []
    columns.reserveCapacity(colCount)
    for idx in 0..<colCount {
      if let cName = sqlite3_column_name(validStmt, Int32(idx)) {
        columns.append(String(cString: cName))
      } else {
        columns.append("col_\(idx)")
      }
    }

    var rows: [[SQLiteValue]] = []
    while true {
      let stepRC = sqlite3_step(validStmt)
      if stepRC == SQLITE_ROW {
        var row: [SQLiteValue] = []
        row.reserveCapacity(colCount)
        for idx in 0..<colCount {
          let colIdx = Int32(idx)
          switch sqlite3_column_type(validStmt, colIdx) {
          case SQLITE_INTEGER:
            row.append(.int(sqlite3_column_int64(validStmt, colIdx)))
          case SQLITE_FLOAT:
            row.append(.double(sqlite3_column_double(validStmt, colIdx)))
          case SQLITE_TEXT:
            if let ptr = sqlite3_column_text(validStmt, colIdx) {
              row.append(.text(String(cString: ptr)))
            } else {
              row.append(.text(""))
            }
          case SQLITE_BLOB:
            let bytes = Int(sqlite3_column_bytes(validStmt, colIdx))
            if bytes > 0, let raw = sqlite3_column_blob(validStmt, colIdx) {
              row.append(.blob(Data(bytes: raw, count: bytes)))
            } else {
              row.append(.blob(Data()))
            }
          default:
            row.append(.null)
          }
        }
        rows.append(row)
      } else if stepRC == SQLITE_DONE {
        break
      } else {
        throw BaristaSQLiteError.stepFailed(sql: sql, message: currentError(db))
      }
    }
    return (columns, rows)
  }

  @discardableResult
  public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws -> Int {
    guard let db else {
      throw BaristaSQLiteError.cannotOpen(path: "", message: "database closed")
    }
    var stmt: OpaquePointer?
    if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
      throw BaristaSQLiteError.prepareFailed(sql: sql, message: currentError(db))
    }
    defer {
      if let stmt { sqlite3_finalize(stmt) }
    }
    guard let validStmt = stmt else {
      throw BaristaSQLiteError.prepareFailed(sql: sql, message: "nil statement")
    }
    try bind(bindings, onto: validStmt, sql: sql, db: db)
    let stepRC = sqlite3_step(validStmt)
    if stepRC != SQLITE_DONE && stepRC != SQLITE_ROW {
      throw BaristaSQLiteError.stepFailed(sql: sql, message: currentError(db))
    }
    return Int(sqlite3_changes(db))
  }

  private func bind(
    _ values: [SQLiteValue],
    onto stmt: OpaquePointer,
    sql: String,
    db: OpaquePointer
  ) throws {
    for (idx, value) in values.enumerated() {
      let param = Int32(idx + 1)
      let rc: Int32
      switch value {
      case .int(let v):
        rc = sqlite3_bind_int64(stmt, param, v)
      case .double(let v):
        rc = sqlite3_bind_double(stmt, param, v)
      case .text(let s):
        rc = s.withCString { cStr in
          sqlite3_bind_text(stmt, param, cStr, -1, sqliteTransient)
        }
      case .blob(let data):
        rc = data.withUnsafeBytes { raw in
          sqlite3_bind_blob(stmt, param, raw.baseAddress, Int32(data.count), sqliteTransient)
        }
      case .null:
        rc = sqlite3_bind_null(stmt, param)
      }
      if rc != SQLITE_OK {
        throw BaristaSQLiteError.prepareFailed(sql: sql, message: currentError(db))
      }
    }
  }

  private func currentError(_ db: OpaquePointer) -> String {
    String(cString: sqlite3_errmsg(db))
  }

  private static func sqliteFileURI(path: String, immutable: Bool) -> String {
    let baseURL = URL(fileURLWithPath: path).absoluteString
    return immutable ? "\(baseURL)?mode=ro&immutable=1" : "\(baseURL)?mode=ro"
  }
}
