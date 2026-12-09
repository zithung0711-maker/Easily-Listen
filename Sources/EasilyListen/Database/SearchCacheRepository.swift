import Foundation

/// DTO lưu kết quả search mạng xuống bảng `search_cache` (TTL 7 ngày).
private struct CachedSongDTO: Codable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let duration: TimeInterval
    let thumbnailURL: String?
    let source: SourceType
    let streamURL: String
    let streamExpiresAt: TimeInterval?
    let videoId: String?
    let streamSourceType: SourceType
    let resolvedVia: SourceType?
    let sourceNote: String?

    init?(song: UnifiedSong) {
        guard case .streaming(let url, let expiresAt, let videoId, let streamSourceType) = song.playInfo else {
            return nil
        }
        self.id = song.id
        self.title = song.title
        self.artist = song.artist
        self.album = song.album
        self.duration = song.duration
        self.thumbnailURL = song.thumbnailURL?.absoluteString
        self.source = song.source
        self.streamURL = url.absoluteString
        self.streamExpiresAt = expiresAt?.timeIntervalSince1970
        self.videoId = videoId
        self.streamSourceType = streamSourceType
        self.resolvedVia = song.resolvedVia
        self.sourceNote = song.sourceNote
    }

    func toUnifiedSong() -> UnifiedSong? {
        guard let url = URL(string: streamURL) else { return nil }
        let thumb = thumbnailURL.flatMap(URL.init(string:))
        let exp = streamExpiresAt.map { Date(timeIntervalSince1970: $0) }
        return UnifiedSong(
            id: id,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            thumbnailURL: thumb,
            source: source,
            playInfo: .streaming(url: url, expiresAt: exp, videoId: videoId, sourceType: streamSourceType),
            resolvedVia: resolvedVia,
            sourceNote: sourceNote
        )
    }
}

/// Repository quản lý bảng `search_cache` trong SQLite.
struct SearchCacheRepository: Sendable {
    static let defaultTTL: TimeInterval = 7 * 86_400

    private let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Trả về kết quả đã cache nếu chưa quá `ttlSeconds`, ngược lại trả về `nil`.
    func fetch(
        source: SourceType,
        query: String,
        ttlSeconds: TimeInterval = SearchCacheRepository.defaultTTL
    ) async throws -> [UnifiedSong]? {
        let key = Self.makeKey(source: source, query: query)
        let sql = """
        SELECT result_json, cached_at
        FROM search_cache
        WHERE query_key = ?
        LIMIT 1;
        """
        let rows = try await database.query(sql, bindings: [.text(key)])
        guard
            let row = rows.first,
            let json = row.text(0),
            let cachedAtUnix = row.int64(1)
        else {
            return nil
        }

        let cachedDate = Date(timeIntervalSince1970: TimeInterval(cachedAtUnix))
        if Date().timeIntervalSince(cachedDate) > ttlSeconds {
            try? await database.execute("DELETE FROM search_cache WHERE query_key = ?;", bindings: [.text(key)])
            return nil
        }

        let data = Data(json.utf8)
        let dtos = try JSONDecoder().decode([CachedSongDTO].self, from: data)
        return dtos.compactMap { $0.toUnifiedSong() }
    }

    /// Lưu kết quả search theo `source + query` với thời điểm hiện tại.
    func save(source: SourceType, query: String, songs: [UnifiedSong]) async throws {
        let key = Self.makeKey(source: source, query: query)
        let dtos = songs.compactMap(CachedSongDTO.init(song:))
        let encoded = try JSONEncoder().encode(dtos)
        let jsonString = String(decoding: encoded, as: UTF8.self)
        let nowUnix = Int64(Date().timeIntervalSince1970)

        let sql = """
        INSERT INTO search_cache (query_key, source, result_json, cached_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(query_key) DO UPDATE SET
            result_json = excluded.result_json,
            cached_at = excluded.cached_at;
        """
        try await database.execute(sql, bindings: [
            .text(key),
            .text(source.rawValue),
            .text(jsonString),
            .integer(nowUnix)
        ])
    }

    private static func makeKey(source: SourceType, query: String) -> String {
        let normalized = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return SHA256Util.hex("\(source.rawValue)|\(normalized)")
    }
}
