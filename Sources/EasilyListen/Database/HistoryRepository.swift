import Foundation

/// Repository quản lý bảng `play_history`.
struct HistoryRepository: Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Tạo bản ghi lịch sử mới (chỉ gọi khi thời lượng nghe > 10s).
    func insertSession(
        songId: String,
        playedAt: Date = Date(),
        positionSec: TimeInterval,
        completed: Bool,
        context: String? = nil
    ) async throws -> Int64 {
        let sql = """
        INSERT INTO play_history (song_id, played_at, position_sec, completed, context)
        VALUES (?, ?, ?, ?, ?);
        """
        let bindings: [SQLValue] = [
            .text(songId),
            .integer(Int64(playedAt.timeIntervalSince1970)),
            .real(positionSec),
            .integer(completed ? 1 : 0),
            context.map { .text($0) } ?? .null
        ]
        return try await database.execute(sql, bindings: bindings)
    }

    /// Cập nhật vị trí nghe và trạng thái hoàn thành cho phiên phát hiện tại.
    func updateSession(
        id: Int64,
        playedAt: Date = Date(),
        positionSec: TimeInterval,
        completed: Bool
    ) async throws {
        let sql = """
        UPDATE play_history
        SET played_at = ?, position_sec = ?, completed = ?
        WHERE id = ?;
        """
        let bindings: [SQLValue] = [
            .integer(Int64(playedAt.timeIntervalSince1970)),
            .real(positionSec),
            .integer(completed ? 1 : 0),
            .integer(id)
        ]
        try await database.execute(sql, bindings: bindings)
    }

    /// "Tiếp tục nghe": completed = 0, position_sec > 30s, lấy phiên mới nhất của mỗi bài.
    func fetchContinueListening(limit: Int = 20) async throws -> [HistoryEntry] {
        let sql = """
        SELECT h.id, h.played_at, h.position_sec, h.completed, h.context,
               s.id, s.source, s.resolved_via, s.title, s.artist, s.album, s.duration_sec,
               s.thumbnail_url, s.file_path, s.stream_url, s.stream_expires_at, s.youtube_video_id, s.added_at
        FROM play_history h
        JOIN songs s ON s.id = h.song_id
        WHERE h.id IN (
            SELECT MAX(id) FROM play_history GROUP BY song_id
        )
        AND h.completed = 0
        AND h.position_sec > 30
        ORDER BY h.played_at DESC
        LIMIT ?;
        """
        let rows = try await database.query(sql, bindings: [.integer(Int64(limit))])
        return rows.compactMap(Self.mapHistoryEntry)
    }

    /// "Nghe gần đây": sắp xếp theo thời gian nghe mới nhất.
    func fetchRecent(limit: Int = 50) async throws -> [HistoryEntry] {
        let sql = """
        SELECT h.id, h.played_at, h.position_sec, h.completed, h.context,
               s.id, s.source, s.resolved_via, s.title, s.artist, s.album, s.duration_sec,
               s.thumbnail_url, s.file_path, s.stream_url, s.stream_expires_at, s.youtube_video_id, s.added_at
        FROM play_history h
        JOIN songs s ON s.id = h.song_id
        ORDER BY h.played_at DESC, h.id DESC
        LIMIT ?;
        """
        let rows = try await database.query(sql, bindings: [.integer(Int64(limit))])
        return rows.compactMap(Self.mapHistoryEntry)
    }

    /// "Nghe nhiều nhất": gom nhóm theo bài hát.
    func fetchMostPlayed(limit: Int = 30) async throws -> [MostPlayedEntry] {
        let sql = """
        SELECT COUNT(*) AS play_count, MAX(h.played_at) AS last_played_at,
               s.id, s.source, s.resolved_via, s.title, s.artist, s.album, s.duration_sec,
               s.thumbnail_url, s.file_path, s.stream_url, s.stream_expires_at, s.youtube_video_id, s.added_at
        FROM play_history h
        JOIN songs s ON s.id = h.song_id
        GROUP BY h.song_id
        ORDER BY play_count DESC, last_played_at DESC
        LIMIT ?;
        """
        let rows = try await database.query(sql, bindings: [.integer(Int64(limit))])
        return rows.compactMap { row in
            guard
                let count = row.int64(0),
                let lastPlayed = row.int64(1),
                let song = SongRepository.mapRow(row, offset: 2)
            else {
                return nil
            }
            return MostPlayedEntry(
                song: song,
                playCount: Int(count),
                lastPlayedAt: Date(timeIntervalSince1970: TimeInterval(lastPlayed))
            )
        }
    }

    private static func mapHistoryEntry(_ row: SQLRow) -> HistoryEntry? {
        guard
            let id = row.int64(0),
            let playedAtSec = row.int64(1),
            let positionSec = row.double(2),
            let completedInt = row.int64(3),
            let song = SongRepository.mapRow(row, offset: 5)
        else {
            return nil
        }

        return HistoryEntry(
            id: id,
            song: song,
            playedAt: Date(timeIntervalSince1970: TimeInterval(playedAtSec)),
            positionSec: positionSec,
            completed: completedInt != 0,
            context: row.text(4)
        )
    }
}
