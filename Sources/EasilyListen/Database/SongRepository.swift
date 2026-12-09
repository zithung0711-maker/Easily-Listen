import Foundation

/// Repository quản lý bảng `songs` và tìm kiếm FTS5.
struct SongRepository: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Thêm mới hoặc cập nhật thông tin bài hát (giữ đồng bộ FTS5 qua trigger).
    func upsert(_ record: SongRecord) async throws {
        let sql = """
        INSERT INTO songs (
            id, source, resolved_via, title, artist, album,
            duration_sec, thumbnail_url, file_path, stream_url,
            stream_expires_at, youtube_video_id, added_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            source = excluded.source,
            resolved_via = excluded.resolved_via,
            title = excluded.title,
            artist = excluded.artist,
            album = excluded.album,
            duration_sec = excluded.duration_sec,
            thumbnail_url = excluded.thumbnail_url,
            file_path = excluded.file_path,
            stream_url = excluded.stream_url,
            stream_expires_at = excluded.stream_expires_at,
            youtube_video_id = excluded.youtube_video_id;
        """

        let bindings: [SQLValue] = [
            .text(record.id),
            .text(record.source.rawValue),
            record.resolvedVia.map { .text($0.rawValue) } ?? .null,
            .text(record.title),
            .text(record.artist),
            record.album.map { .text($0) } ?? .null,
            .real(record.durationSec),
            record.thumbnailURL.map { .text($0) } ?? .null,
            record.filePath.map { .text($0) } ?? .null,
            record.streamURL.map { .text($0) } ?? .null,
            record.streamExpiresAt.map { .integer(Int64($0.timeIntervalSince1970)) } ?? .null,
            record.youtubeVideoId.map { .text($0) } ?? .null,
            .integer(Int64(record.addedAt.timeIntervalSince1970))
        ]

        try await database.execute(sql, bindings: bindings)
    }

    /// Lấy toàn bộ bài hát trong thư viện (hoặc lọc theo source).
    func fetchAll(source: SourceType? = nil) async throws -> [SongRecord] {
        let sql: String
        let bindings: [SQLValue]
        if let source {
            sql = """
            SELECT id, source, resolved_via, title, artist, album, duration_sec,
                   thumbnail_url, file_path, stream_url, stream_expires_at, youtube_video_id, added_at
            FROM songs
            WHERE source = ?
            ORDER BY added_at DESC, title COLLATE NOCASE ASC;
            """
            bindings = [.text(source.rawValue)]
        } else {
            sql = """
            SELECT id, source, resolved_via, title, artist, album, duration_sec,
                   thumbnail_url, file_path, stream_url, stream_expires_at, youtube_video_id, added_at
            FROM songs
            ORDER BY added_at DESC, title COLLATE NOCASE ASC;
            """
            bindings = []
        }

        let rows = try await database.query(sql, bindings: bindings)
        return rows.compactMap { Self.mapRow($0) }
    }

    func fetchById(_ id: String) async throws -> SongRecord? {
        let sql = """
        SELECT id, source, resolved_via, title, artist, album, duration_sec,
               thumbnail_url, file_path, stream_url, stream_expires_at, youtube_video_id, added_at
        FROM songs
        WHERE id = ?
        LIMIT 1;
        """
        let rows = try await database.query(sql, bindings: [.text(id)])
        return rows.first.flatMap { Self.mapRow($0) }
    }

    /// Tìm kiếm nhanh qua FTS5; tự động làm sạch token để tránh lỗi cú pháp FTS5.
    func searchFTS(query rawQuery: String, source: SourceType? = nil, limit: Int = 100) async throws -> [SongRecord] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try await fetchAll(source: source)
        }

        if let ftsExpression = Self.makeFTSExpression(from: trimmed) {
            let sql: String
            var bindings: [SQLValue] = [.text(ftsExpression)]
            if let source {
                sql = """
                SELECT s.id, s.source, s.resolved_via, s.title, s.artist, s.album, s.duration_sec,
                       s.thumbnail_url, s.file_path, s.stream_url, s.stream_expires_at, s.youtube_video_id, s.added_at
                FROM songs_fts f
                JOIN songs s ON s.rowid = f.rowid
                WHERE songs_fts MATCH ? AND s.source = ?
                ORDER BY bm25(songs_fts) ASC
                LIMIT ?;
                """
                bindings.append(.text(source.rawValue))
                bindings.append(.integer(Int64(limit)))
            } else {
                sql = """
                SELECT s.id, s.source, s.resolved_via, s.title, s.artist, s.album, s.duration_sec,
                       s.thumbnail_url, s.file_path, s.stream_url, s.stream_expires_at, s.youtube_video_id, s.added_at
                FROM songs_fts f
                JOIN songs s ON s.rowid = f.rowid
                WHERE songs_fts MATCH ?
                ORDER BY bm25(songs_fts) ASC
                LIMIT ?;
                """
                bindings.append(.integer(Int64(limit)))
            }

            let rows = try await database.query(sql, bindings: bindings)
            return rows.compactMap { Self.mapRow($0) }
        }

        // Fallback LIKE nếu chuỗi chỉ chứa ký tự đặc biệt.
        let likePattern = "%\(trimmed)%"
        let sql = """
        SELECT id, source, resolved_via, title, artist, album, duration_sec,
               thumbnail_url, file_path, stream_url, stream_expires_at, youtube_video_id, added_at
        FROM songs
        WHERE (title LIKE ? OR artist LIKE ? OR album LIKE ?)
        \(source != nil ? "AND source = ?" : "")
        LIMIT ?;
        """
        var bindings: [SQLValue] = [.text(likePattern), .text(likePattern), .text(likePattern)]
        if let source { bindings.append(.text(source.rawValue)) }
        bindings.append(.integer(Int64(limit)))

        let rows = try await database.query(sql, bindings: bindings)
        return rows.compactMap { Self.mapRow($0) }
    }

    func delete(id: String) async throws {
        try await database.execute("DELETE FROM songs WHERE id = ?;", bindings: [.text(id)])
    }

    // MARK: - Helpers

    private static func makeFTSExpression(from rawQuery: String) -> String? {
        let tokens = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    static func mapRow(_ row: SQLRow, offset: Int = 0) -> SongRecord? {
        guard
            let id = row.text(offset + 0),
            let sourceRaw = row.text(offset + 1),
            let source = SourceType(rawValue: sourceRaw),
            let title = row.text(offset + 3)
        else {
            return nil
        }

        let resolvedVia = row.text(offset + 2).flatMap(SourceType.init(rawValue:))
        let artist = row.text(offset + 4) ?? "Không rõ nghệ sĩ"
        let album = row.text(offset + 5)
        let durationSec = row.double(offset + 6) ?? 0
        let thumbnailURL = row.text(offset + 7)
        let filePath = row.text(offset + 8)
        let streamURL = row.text(offset + 9)
        let expiresAt = row.int64(offset + 10).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        let videoId = row.text(offset + 11)
        let addedAt = Date(timeIntervalSince1970: TimeInterval(row.int64(offset + 12) ?? 0))

        return SongRecord(
            id: id,
            source: source,
            resolvedVia: resolvedVia,
            title: title,
            artist: artist,
            album: album,
            durationSec: durationSec,
            thumbnailURL: thumbnailURL,
            filePath: filePath,
            streamURL: streamURL,
            streamExpiresAt: expiresAt,
            youtubeVideoId: videoId,
            addedAt: addedAt
        )
    }
}
