import Foundation
import SQLite3

/// Giá trị bind/đọc an toàn concurrency cho SQLite C API.
enum SQLValue: Sendable, Hashable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
}

/// Một dòng kết quả trả về từ câu truy vấn SQLite.
struct SQLRow: Sendable {
    let values: [SQLValue]

    func text(_ index: Int) -> String? {
        guard index < values.count else { return nil }
        if case .text(let value) = values[index] {
            return value
        }
        return nil
    }

    func int64(_ index: Int) -> Int64? {
        guard index < values.count else { return nil }
        switch values[index] {
        case .integer(let value):
            return value
        case .real(let value):
            return Int64(value)
        default:
            return nil
        }
    }

    func double(_ index: Int) -> Double? {
        guard index < values.count else { return nil }
        switch values[index] {
        case .real(let value):
            return value
        case .integer(let value):
            return Double(value)
        default:
            return nil
        }
    }
}

enum DatabaseError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case executionFailed(String)
    case notInitialized

    var errorDescription: String? {
        switch self {
        case .openFailed(let message):
            return "Không mở được SQLite database: \(message)"
        case .prepareFailed(let message):
            return "Lỗi chuẩn bị câu lệnh SQL: \(message)"
        case .executionFailed(let message):
            return "Lỗi thực thi SQL: \(message)"
        case .notInitialized:
            return "Database chưa được khởi tạo."
        }
    }
}

/// Actor quản lý kết nối SQLite3 raw C API (WAL mode, FTS5, migration theo `user_version`).
actor Database {
    private let databaseURL: URL
    private nonisolated(unsafe) var db: OpaquePointer?

    init(databaseURL: URL? = nil) {
        if let databaseURL {
            self.databaseURL = databaseURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.databaseURL = appSupport
                .appendingPathComponent("EasilyListen", isDirectory: true)
                .appendingPathComponent("easily_listen.sqlite")
        }
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    /// Mở kết nối SQLite, bật WAL/FK và chạy migration nếu cần.
    func prepare() throws {
        if db != nil { return }

        let parentDir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard result == SQLITE_OK, let openedHandle = handle else {
            let errMsg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError.openFailed(errMsg)
        }

        self.db = openedHandle

        try executeBatch("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;
        PRAGMA busy_timeout = 5000;
        """)

        try migrateIfNeeded()
    }

    /// Thực thi một câu SQL có tham số bind.
    @discardableResult
    func execute(_ sql: String, bindings: [SQLValue] = []) throws -> Int64 {
        try prepare()
        guard let db else { throw DatabaseError.notInitialized }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }

        try bindValues(bindings, to: stmt)

        let stepResult = sqlite3_step(stmt)
        guard stepResult == SQLITE_DONE || stepResult == SQLITE_ROW else {
            throw DatabaseError.executionFailed(lastErrorMessage())
        }

        return sqlite3_last_insert_rowid(db)
    }

    /// Thực thi truy vấn SELECT và trả về danh sách `SQLRow`.
    func query(_ sql: String, bindings: [SQLValue] = []) throws -> [SQLRow] {
        try prepare()
        guard let db else { throw DatabaseError.notInitialized }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw DatabaseError.prepareFailed(lastErrorMessage())
        }
        defer { sqlite3_finalize(stmt) }

        try bindValues(bindings, to: stmt)

        var rows: [SQLRow] = []
        let columnCount = Int(sqlite3_column_count(stmt))

        while true {
            let stepResult = sqlite3_step(stmt)
            if stepResult == SQLITE_ROW {
                var values: [SQLValue] = []
                values.reserveCapacity(columnCount)

                for col in 0..<columnCount {
                    let colIdx = Int32(col)
                    switch sqlite3_column_type(stmt, colIdx) {
                    case SQLITE_INTEGER:
                        values.append(.integer(sqlite3_column_int64(stmt, colIdx)))
                    case SQLITE_FLOAT:
                        values.append(.real(sqlite3_column_double(stmt, colIdx)))
                    case SQLITE_TEXT:
                        if let cStr = sqlite3_column_text(stmt, colIdx) {
                            values.append(.text(String(cString: cStr)))
                        } else {
                            values.append(.null)
                        }
                    default:
                        values.append(.null)
                    }
                }
                rows.append(SQLRow(values: values))
            } else if stepResult == SQLITE_DONE {
                break
            } else {
                throw DatabaseError.executionFailed(lastErrorMessage())
            }
        }

        return rows
    }

    // MARK: - Migration

    private func migrateIfNeeded() throws {
        let rows = try query("PRAGMA user_version;")
        let currentVersion = rows.first?.int64(0) ?? 0

        if currentVersion < 1 {
            try applyMigrationV1()
        }
    }

    private func applyMigrationV1() throws {
        // Tạo toàn bộ schema v1 + FTS5 + 3 trigger đồng bộ trong 1 transaction.
        try executeBatch("""
        BEGIN TRANSACTION;

        CREATE TABLE IF NOT EXISTS songs (
            id TEXT PRIMARY KEY,
            source TEXT NOT NULL,
            resolved_via TEXT,
            title TEXT NOT NULL,
            artist TEXT,
            album TEXT,
            duration_sec REAL,
            thumbnail_url TEXT,
            file_path TEXT,
            stream_url TEXT,
            stream_expires_at INTEGER,
            youtube_video_id TEXT,
            added_at INTEGER NOT NULL
        );

        CREATE VIRTUAL TABLE IF NOT EXISTS songs_fts USING fts5(
            title,
            artist,
            album,
            content='songs',
            content_rowid='rowid'
        );

        CREATE TRIGGER IF NOT EXISTS songs_ai AFTER INSERT ON songs BEGIN
            INSERT INTO songs_fts(rowid, title, artist, album)
            VALUES (new.rowid, new.title, new.artist, new.album);
        END;

        CREATE TRIGGER IF NOT EXISTS songs_ad AFTER DELETE ON songs BEGIN
            INSERT INTO songs_fts(songs_fts, rowid, title, artist, album)
            VALUES ('delete', old.rowid, old.title, old.artist, old.album);
        END;

        CREATE TRIGGER IF NOT EXISTS songs_au AFTER UPDATE ON songs BEGIN
            INSERT INTO songs_fts(songs_fts, rowid, title, artist, album)
            VALUES ('delete', old.rowid, old.title, old.artist, old.album);
            INSERT INTO songs_fts(rowid, title, artist, album)
            VALUES (new.rowid, new.title, new.artist, new.album);
        END;

        CREATE TABLE IF NOT EXISTS play_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            song_id TEXT NOT NULL,
            played_at INTEGER NOT NULL,
            position_sec REAL NOT NULL,
            completed INTEGER NOT NULL DEFAULT 0,
            context TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_history_song ON play_history(song_id);
        CREATE INDEX IF NOT EXISTS idx_history_time ON play_history(played_at DESC);

        CREATE TABLE IF NOT EXISTS playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            is_offline_pinned INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS playlist_songs (
            playlist_id TEXT NOT NULL,
            song_id TEXT NOT NULL,
            position INTEGER NOT NULL,
            PRIMARY KEY (playlist_id, song_id)
        );

        CREATE TABLE IF NOT EXISTS audio_cache (
            song_id TEXT PRIMARY KEY,
            cache_path TEXT NOT NULL,
            file_size_bytes INTEGER,
            downloaded_at INTEGER NOT NULL,
            last_played_at INTEGER NOT NULL,
            pinned_by_playlist_id TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_cache_last_played ON audio_cache(last_played_at);

        CREATE TABLE IF NOT EXISTS search_cache (
            query_key TEXT PRIMARY KEY,
            source TEXT NOT NULL,
            result_json TEXT NOT NULL,
            cached_at INTEGER NOT NULL
        );

        PRAGMA user_version = 1;
        COMMIT;
        """)
    }

    // MARK: - Helpers

    private func executeBatch(_ sql: String) throws {
        guard let db else { throw DatabaseError.notInitialized }
        var errMsgPtr: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errMsgPtr)
        if result != SQLITE_OK {
            let message = errMsgPtr.map { String(cString: $0) } ?? lastErrorMessage()
            if let errMsgPtr { sqlite3_free(errMsgPtr) }
            throw DatabaseError.executionFailed(message)
        }
    }

    private func bindValues(_ bindings: [SQLValue], to stmt: OpaquePointer) throws {
        let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in bindings.enumerated() {
            let sqlIndex = Int32(index + 1)
            let code: Int32
            switch value {
            case .null:
                code = sqlite3_bind_null(stmt, sqlIndex)
            case .integer(let intValue):
                code = sqlite3_bind_int64(stmt, sqlIndex, intValue)
            case .real(let doubleValue):
                code = sqlite3_bind_double(stmt, sqlIndex, doubleValue)
            case .text(let stringValue):
                code = sqlite3_bind_text(stmt, sqlIndex, stringValue, -1, sqliteTransient)
            }
            guard code == SQLITE_OK else {
                throw DatabaseError.executionFailed(lastErrorMessage())
            }
        }
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}
