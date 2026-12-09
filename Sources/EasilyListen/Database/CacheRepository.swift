import Foundation

/// Repository quản lý bảng `audio_cache` (phục vụ cache 30 ngày & pin offline ở M2/M3).
struct CacheRepository: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func upsert(_ record: AudioCacheRecord) async throws {
        let sql = """
        INSERT INTO audio_cache (
            song_id, cache_path, file_size_bytes, downloaded_at, last_played_at, pinned_by_playlist_id
        ) VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(song_id) DO UPDATE SET
            cache_path = excluded.cache_path,
            file_size_bytes = excluded.file_size_bytes,
            last_played_at = excluded.last_played_at,
            pinned_by_playlist_id = COALESCE(excluded.pinned_by_playlist_id, audio_cache.pinned_by_playlist_id);
        """
        try await database.execute(sql, bindings: [
            .text(record.songId),
            .text(record.cachePath),
            .integer(record.fileSizeBytes),
            .integer(Int64(record.downloadedAt.timeIntervalSince1970)),
            .integer(Int64(record.lastPlayedAt.timeIntervalSince1970)),
            record.pinnedByPlaylistId.map { .text($0) } ?? .null
        ])
    }

    func fetch(songId: String) async throws -> AudioCacheRecord? {
        let sql = """
        SELECT song_id, cache_path, file_size_bytes, downloaded_at, last_played_at, pinned_by_playlist_id
        FROM audio_cache
        WHERE song_id = ?
        LIMIT 1;
        """
        let rows = try await database.query(sql, bindings: [.text(songId)])
        return rows.first.flatMap(Self.mapRow)
    }

    func touchLastPlayed(songId: String, at date: Date = Date()) async throws {
        try await database.execute(
            "UPDATE audio_cache SET last_played_at = ? WHERE song_id = ?;",
            bindings: [.integer(Int64(date.timeIntervalSince1970)), .text(songId)]
        )
    }

    func setPinned(songId: String, playlistId: String?) async throws {
        try await database.execute(
            "UPDATE audio_cache SET pinned_by_playlist_id = ? WHERE song_id = ?;",
            bindings: [playlistId.map { .text($0) } ?? .null, .text(songId)]
        )
    }

    func unpinAll(playlistId: String) async throws {
        try await database.execute(
            "UPDATE audio_cache SET pinned_by_playlist_id = NULL WHERE pinned_by_playlist_id = ?;",
            bindings: [.text(playlistId)]
        )
    }

    func fetchExpiredUnpinned(olderThan cutoffDate: Date) async throws -> [AudioCacheRecord] {
        let sql = """
        SELECT song_id, cache_path, file_size_bytes, downloaded_at, last_played_at, pinned_by_playlist_id
        FROM audio_cache
        WHERE last_played_at < ? AND pinned_by_playlist_id IS NULL;
        """
        let rows = try await database.query(sql, bindings: [.integer(Int64(cutoffDate.timeIntervalSince1970))])
        return rows.compactMap(Self.mapRow)
    }

    func delete(songId: String) async throws {
        try await database.execute("DELETE FROM audio_cache WHERE song_id = ?;", bindings: [.text(songId)])
    }

    private static func mapRow(_ row: SQLRow) -> AudioCacheRecord? {
        guard
            let songId = row.text(0),
            let cachePath = row.text(1),
            let downloadedAt = row.int64(3),
            let lastPlayedAt = row.int64(4)
        else {
            return nil
        }
        return AudioCacheRecord(
            songId: songId,
            cachePath: cachePath,
            fileSizeBytes: row.int64(2) ?? 0,
            downloadedAt: Date(timeIntervalSince1970: TimeInterval(downloadedAt)),
            lastPlayedAt: Date(timeIntervalSince1970: TimeInterval(lastPlayedAt)),
            pinnedByPlaylistId: row.text(5)
        )
    }
}
