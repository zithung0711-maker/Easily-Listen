import Foundation

/// Repository quản lý bảng `playlists` và `playlist_songs` (nền tảng cho Group Offline ở M3 & CRUD ở M4).
struct PlaylistRepository: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func create(name: String, isOfflinePinned: Bool = false) async throws -> PlaylistRecord {
        let id = UUID().uuidString
        let now = Date()
        let sql = """
        INSERT INTO playlists (id, name, is_offline_pinned, created_at)
        VALUES (?, ?, ?, ?);
        """
        try await database.execute(sql, bindings: [
            .text(id),
            .text(name),
            .integer(isOfflinePinned ? 1 : 0),
            .integer(Int64(now.timeIntervalSince1970))
        ])
        return PlaylistRecord(id: id, name: name, isOfflinePinned: isOfflinePinned, createdAt: now)
    }

    func fetchAll() async throws -> [PlaylistRecord] {
        let sql = """
        SELECT id, name, is_offline_pinned, created_at
        FROM playlists
        ORDER BY created_at DESC;
        """
        let rows = try await database.query(sql)
        return rows.compactMap { row in
            guard
                let id = row.text(0),
                let name = row.text(1),
                let pinned = row.int64(2),
                let createdAt = row.int64(3)
            else {
                return nil
            }
            return PlaylistRecord(
                id: id,
                name: name,
                isOfflinePinned: pinned != 0,
                createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt))
            )
        }
    }

    func addSong(playlistId: String, songId: String) async throws {
        let nextPosRows = try await database.query(
            "SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_songs WHERE playlist_id = ?;",
            bindings: [.text(playlistId)]
        )
        let position = nextPosRows.first?.int64(0) ?? 0
        let sql = """
        INSERT OR IGNORE INTO playlist_songs (playlist_id, song_id, position)
        VALUES (?, ?, ?);
        """
        try await database.execute(sql, bindings: [
            .text(playlistId),
            .text(songId),
            .integer(position)
        ])
    }

    func removeSong(playlistId: String, songId: String) async throws {
        try await database.execute(
            "DELETE FROM playlist_songs WHERE playlist_id = ? AND song_id = ?;",
            bindings: [.text(playlistId), .text(songId)]
        )
    }

    func fetchSongs(playlistId: String) async throws -> [SongRecord] {
        let sql = """
        SELECT s.id, s.source, s.resolved_via, s.title, s.artist, s.album, s.duration_sec,
               s.thumbnail_url, s.file_path, s.stream_url, s.stream_expires_at, s.youtube_video_id, s.added_at
        FROM playlist_songs ps
        JOIN songs s ON s.id = ps.song_id
        WHERE ps.playlist_id = ?
        ORDER BY ps.position ASC;
        """
        let rows = try await database.query(sql, bindings: [.text(playlistId)])
        return rows.compactMap { SongRepository.mapRow($0) }
    }

    func setOfflinePinned(playlistId: String, isPinned: Bool) async throws {
        try await database.execute(
            "UPDATE playlists SET is_offline_pinned = ? WHERE id = ?;",
            bindings: [.integer(isPinned ? 1 : 0), .text(playlistId)]
        )
    }

    func rename(playlistId: String, name: String) async throws {
        try await database.execute(
            "UPDATE playlists SET name = ? WHERE id = ?;",
            bindings: [.text(name), .text(playlistId)]
        )
    }

    func reorderSongs(playlistId: String, orderedSongIds: [String]) async throws {
        for (index, songId) in orderedSongIds.enumerated() {
            try await database.execute(
                "UPDATE playlist_songs SET position = ? WHERE playlist_id = ? AND song_id = ?;",
                bindings: [.integer(Int64(index)), .text(playlistId), .text(songId)]
            )
        }
    }

    func delete(playlistId: String) async throws {
        try await database.execute("DELETE FROM playlist_songs WHERE playlist_id = ?;", bindings: [.text(playlistId)])
        try await database.execute("DELETE FROM playlists WHERE id = ?;", bindings: [.text(playlistId)])
    }

    /// Upsert playlist từ cloud sync (giữ nguyên ID và timestamp tạo).
    func upsertFromSync(_ record: PlaylistRecord) async throws {
        let sql = """
        INSERT INTO playlists (id, name, is_offline_pinned, created_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            is_offline_pinned = excluded.is_offline_pinned;
        """
        try await database.execute(sql, bindings: [
            .text(record.id),
            .text(record.name),
            .integer(record.isOfflinePinned ? 1 : 0),
            .integer(Int64(record.createdAt.timeIntervalSince1970))
        ])
    }

    /// Thay toàn bộ danh sách bài hát trong playlist theo thứ tự từ cloud sync.
    func replaceSongsFromSync(playlistId: String, orderedSongIds: [String]) async throws {
        try await database.execute(
            "DELETE FROM playlist_songs WHERE playlist_id = ?;",
            bindings: [.text(playlistId)]
        )
        for (index, songId) in orderedSongIds.enumerated() {
            try await database.execute(
                "INSERT OR IGNORE INTO playlist_songs (playlist_id, song_id, position) VALUES (?, ?, ?);",
                bindings: [.text(playlistId), .text(songId), .integer(Int64(index))]
            )
        }
    }
}
