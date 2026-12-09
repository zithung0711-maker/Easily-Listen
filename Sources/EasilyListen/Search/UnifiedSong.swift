import Foundation

/// Nguồn nhạc hỗ trợ trong ứng dụng.
enum SourceType: String, Codable, Sendable, CaseIterable {
    case local
    case youtube
    case soundcloud
    case spotify
    case applemusic
    case jamendo

    /// Tên hiển thị ngắn gọn trên giao diện.
    var displayName: String {
        switch self {
        case .local:
            return "Local"
        case .youtube:
            return "YouTube"
        case .soundcloud:
            return "SoundCloud"
        case .spotify:
            return "Spotify"
        case .applemusic:
            return "Apple Music"
        case .jamendo:
            return "Jamendo"
        }
    }
}

/// Thông tin nguồn phát cụ thể cho một bài hát.
enum PlayInfo: Hashable, Sendable {
    case localFile(URL)
    case streaming(url: URL, expiresAt: Date?, videoId: String?, sourceType: SourceType)

    /// Nguồn thực tế dùng để phát audio.
    var sourceType: SourceType {
        switch self {
        case .localFile:
            return .local
        case .streaming(_, _, _, let sourceType):
            return sourceType
        }
    }
}

/// Mô hình bài hát thống nhất giữa các nguồn tìm kiếm và trình phát.
struct UnifiedSong: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let duration: TimeInterval
    let thumbnailURL: URL?
    let source: SourceType
    let playInfo: PlayInfo
    /// Khác `nil` khi metadata từ nguồn này được resolve audio qua nguồn khác (vd: Spotify -> YouTube).
    let resolvedVia: SourceType?
    /// Ghi chú phụ hiển thị dưới tên nghệ sĩ (dùng cho fallback M3 như SoundCloud Go+ SNIP).
    let sourceNote: String?

    init(
        id: String,
        title: String,
        artist: String,
        album: String? = nil,
        duration: TimeInterval,
        thumbnailURL: URL? = nil,
        source: SourceType,
        playInfo: PlayInfo,
        resolvedVia: SourceType? = nil,
        sourceNote: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.thumbnailURL = thumbnailURL
        self.source = source
        self.playInfo = playInfo
        self.resolvedVia = resolvedVia
        self.sourceNote = sourceNote
    }

    /// Chuyển sang bản ghi lưu SQLite.
    func toSongRecord(relativeFilePath: String? = nil, addedAt: Date = Date()) -> SongRecord {
        let streamURLString: String?
        let expiresAt: Date?
        let videoId: String?

        switch playInfo {
        case .localFile:
            streamURLString = nil
            expiresAt = nil
            videoId = nil
        case .streaming(let url, let exp, let ytId, _):
            streamURLString = url.absoluteString
            expiresAt = exp
            videoId = ytId
        }

        return SongRecord(
            id: id,
            source: source,
            resolvedVia: resolvedVia,
            title: title,
            artist: artist,
            album: album,
            durationSec: duration,
            thumbnailURL: thumbnailURL?.absoluteString,
            filePath: relativeFilePath,
            streamURL: streamURLString,
            streamExpiresAt: expiresAt,
            youtubeVideoId: videoId,
            addedAt: addedAt
        )
    }
}

/// Bản ghi tương ứng bảng `songs` trong SQLite.
struct SongRecord: Identifiable, Hashable, Sendable {
    let id: String
    let source: SourceType
    let resolvedVia: SourceType?
    let title: String
    let artist: String
    let album: String?
    let durationSec: TimeInterval
    let thumbnailURL: String?
    /// Đường dẫn tương đối tính từ `Documents/` đối với nhạc local.
    let filePath: String?
    let streamURL: String?
    let streamExpiresAt: Date?
    let youtubeVideoId: String?
    let addedAt: Date

    /// Chuyển bản ghi DB thành `UnifiedSong` để hiển thị và phát.
    func toUnifiedSong(documentsURL: URL) -> UnifiedSong? {
        let thumb = thumbnailURL.flatMap(URL.init(string:))

        if source == .local, let filePath {
            let fileURL = documentsURL.appendingPathComponent(filePath)
            return UnifiedSong(
                id: id,
                title: title,
                artist: artist,
                album: album,
                duration: durationSec,
                thumbnailURL: thumb,
                source: .local,
                playInfo: .localFile(fileURL),
                resolvedVia: nil
            )
        }

        if let streamURL, let url = URL(string: streamURL) {
            let effectiveSource = resolvedVia ?? source
            return UnifiedSong(
                id: id,
                title: title,
                artist: artist,
                album: album,
                duration: durationSec,
                thumbnailURL: thumb,
                source: source,
                playInfo: .streaming(
                    url: url,
                    expiresAt: streamExpiresAt,
                    videoId: youtubeVideoId,
                    sourceType: effectiveSource
                ),
                resolvedVia: resolvedVia
            )
        }

        return nil
    }
}

/// Mục lịch sử phát dùng cho "Tiếp tục nghe" và "Nghe gần đây".
struct HistoryEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let song: SongRecord
    let playedAt: Date
    let positionSec: TimeInterval
    let completed: Bool
    let context: String?
}

/// Mục thống kê dùng cho "Nghe nhiều nhất".
struct MostPlayedEntry: Identifiable, Hashable, Sendable {
    var id: String { song.id }
    let song: SongRecord
    let playCount: Int
    let lastPlayedAt: Date
}

/// Bản ghi playlist tương ứng bảng `playlists`.
struct PlaylistRecord: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isOfflinePinned: Bool
    let createdAt: Date
}

/// Bản ghi cache offline tương ứng bảng `audio_cache`.
struct AudioCacheRecord: Identifiable, Hashable, Sendable {
    var id: String { songId }
    let songId: String
    let cachePath: String
    let fileSizeBytes: Int64
    let downloadedAt: Date
    let lastPlayedAt: Date
    let pinnedByPlaylistId: String?
}
