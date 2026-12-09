import Foundation

/// Dịch vụ đồng bộ Playlist 2 chiều với Cloudflare Workers + D1 (metadata JSON nhẹ, không gửi file audio).
@MainActor
final class PlaylistSyncService: ObservableObject {
    @Published var syncBaseURL: String {
        didSet {
            UserDefaults.standard.set(syncBaseURL, forKey: Keys.baseURL)
        }
    }
    @Published var syncToken: String {
        didSet {
            UserDefaults.standard.set(syncToken, forKey: Keys.token)
        }
    }
    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var lastSyncDate: Date?
    @Published var statusMessage: String?

    private let playlistRepository: PlaylistRepository
    private let songRepository: SongRepository
    private let audioCacheManager: AudioCacheManager
    private let session: URLSession

    private enum Keys {
        static let baseURL = "sync_base_url"
        static let token = "sync_token"
        static let lastSyncAt = "sync_last_at"
        static let deletedPlaylists = "sync_deleted_playlists"
        static let deletedPlaylistSongs = "sync_deleted_playlist_songs"
        static let playlistUpdatedAt = "sync_playlist_updated_at"
        static let playlistSongUpdatedAt = "sync_playlist_song_updated_at"
    }

    init(
        playlistRepository: PlaylistRepository,
        songRepository: SongRepository,
        audioCacheManager: AudioCacheManager,
        session: URLSession = .shared
    ) {
        self.playlistRepository = playlistRepository
        self.songRepository = songRepository
        self.audioCacheManager = audioCacheManager
        self.session = session
        self.syncBaseURL = UserDefaults.standard.string(forKey: Keys.baseURL) ?? ""
        self.syncToken = UserDefaults.standard.string(forKey: Keys.token) ?? ""
        let savedTs = UserDefaults.standard.double(forKey: Keys.lastSyncAt)
        self.lastSyncDate = savedTs > 0 ? Date(timeIntervalSince1970: savedTs) : nil
    }

    var isConfigured: Bool {
        !normalizedBaseURL.isEmpty && !syncToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var normalizedBaseURL: String {
        var trimmed = syncBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    // MARK: - Local Mutation Tracking (Last-Write-Wins + Tombstones)

    func markPlaylistModified(id: String) {
        var map = loadTimestampMap(forKey: Keys.playlistUpdatedAt)
        map[id] = Int64(Date().timeIntervalSince1970)
        UserDefaults.standard.set(map, forKey: Keys.playlistUpdatedAt)
    }

    func markPlaylistDeleted(id: String) {
        var deleted = loadTimestampMap(forKey: Keys.deletedPlaylists)
        deleted[id] = Int64(Date().timeIntervalSince1970)
        UserDefaults.standard.set(deleted, forKey: Keys.deletedPlaylists)
    }

    func markPlaylistSongModified(playlistId: String, songId: String) {
        var map = loadTimestampMap(forKey: Keys.playlistSongUpdatedAt)
        map["\(playlistId)|\(songId)"] = Int64(Date().timeIntervalSince1970)
        UserDefaults.standard.set(map, forKey: Keys.playlistSongUpdatedAt)
    }

    func markPlaylistSongDeleted(playlistId: String, songId: String) {
        var deleted = loadTimestampMap(forKey: Keys.deletedPlaylistSongs)
        deleted["\(playlistId)|\(songId)"] = Int64(Date().timeIntervalSince1970)
        UserDefaults.standard.set(deleted, forKey: Keys.deletedPlaylistSongs)
    }

    // MARK: - Two-Way Sync

    func syncNow(onOfflineSongsToCache: (([UnifiedSong], String) async -> Void)? = nil) async {
        guard isConfigured else {
            statusMessage = "Chưa nhập Sync URL hoặc Token."
            return
        }
        guard !isSyncing else { return }

        isSyncing = true
        statusMessage = nil
        defer { isSyncing = false }

        do {
            try await pushLocalChanges()
            let pulledCount = try await pullRemoteSnapshot(onOfflineSongsToCache: onOfflineSongsToCache)
            let now = Date()
            lastSyncDate = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Keys.lastSyncAt)
            statusMessage = "Đồng bộ xong (\(pulledCount) playlist)."
        } catch {
            statusMessage = "Lỗi đồng bộ: \(error.localizedDescription)"
        }
    }

    private func pushLocalChanges() async throws {
        guard let url = URL(string: "\(normalizedBaseURL)/sync") else {
            throw URLError(.badURL)
        }

        let playlists = try await playlistRepository.fetchAll()
        let playlistUpdatedMap = loadTimestampMap(forKey: Keys.playlistUpdatedAt)
        let psUpdatedMap = loadTimestampMap(forKey: Keys.playlistSongUpdatedAt)
        let nowSec = Int64(Date().timeIntervalSince1970)

        var syncPlaylists: [RemotePlaylist] = []
        var syncSongsById: [String: RemoteSong] = [:]
        var syncPlaylistSongs: [RemotePlaylistSong] = []

        for playlist in playlists {
            let updatedAt = playlistUpdatedMap[playlist.id] ?? Int64(playlist.createdAt.timeIntervalSince1970)
            syncPlaylists.append(RemotePlaylist(
                id: playlist.id,
                name: playlist.name,
                isOfflinePinned: playlist.isOfflinePinned ? 1 : 0,
                createdAt: Int64(playlist.createdAt.timeIntervalSince1970),
                updatedAt: updatedAt,
                deletedAt: nil
            ))

            let songs = try await playlistRepository.fetchSongs(playlistId: playlist.id)
            for (index, song) in songs.enumerated() {
                syncSongsById[song.id] = RemoteSong(
                    id: song.id,
                    source: song.source.rawValue,
                    resolvedVia: song.resolvedVia?.rawValue,
                    title: song.title,
                    artist: song.artist,
                    album: song.album,
                    durationSec: song.durationSec,
                    thumbnailUrl: song.thumbnailURL,
                    youtubeVideoId: song.youtubeVideoId,
                    streamUrl: song.streamURL,
                    updatedAt: max(updatedAt, Int64(song.addedAt.timeIntervalSince1970))
                )

                let key = "\(playlist.id)|\(song.id)"
                syncPlaylistSongs.append(RemotePlaylistSong(
                    playlistId: playlist.id,
                    songId: song.id,
                    position: index,
                    updatedAt: psUpdatedMap[key] ?? updatedAt,
                    deletedAt: nil
                ))
            }
        }

        // Gửi tombstones (playlist / bài hát đã xoá trên máy này).
        let deletedPlaylists = loadTimestampMap(forKey: Keys.deletedPlaylists)
        for (playlistId, deletedAt) in deletedPlaylists {
            syncPlaylists.append(RemotePlaylist(
                id: playlistId,
                name: "",
                isOfflinePinned: 0,
                createdAt: deletedAt,
                updatedAt: deletedAt,
                deletedAt: deletedAt
            ))
        }

        let deletedPS = loadTimestampMap(forKey: Keys.deletedPlaylistSongs)
        for (composite, deletedAt) in deletedPS {
            let parts = composite.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            syncPlaylistSongs.append(RemotePlaylistSong(
                playlistId: parts[0],
                songId: parts[1],
                position: 0,
                updatedAt: max(deletedAt, nowSec - 1),
                deletedAt: deletedAt
            ))
        }

        let body = SyncUploadBody(
            songs: Array(syncSongsById.values),
            playlists: syncPlaylists,
            playlistSongs: syncPlaylistSongs
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(syncToken.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "PlaylistSync", code: code, userInfo: [
                NSLocalizedDescriptionKey: "Server trả lỗi HTTP \(code)"
            ])
        }

        UserDefaults.standard.removeObject(forKey: Keys.deletedPlaylists)
        UserDefaults.standard.removeObject(forKey: Keys.deletedPlaylistSongs)
    }

    private func pullRemoteSnapshot(onOfflineSongsToCache: (([UnifiedSong], String) async -> Void)?) async throws -> Int {
        guard let url = URL(string: "\(normalizedBaseURL)/sync?since=0") else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(syncToken.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "PlaylistSync", code: code, userInfo: [
                NSLocalizedDescriptionKey: "Server trả lỗi HTTP \(code)"
            ])
        }

        let snapshot = try JSONDecoder().decode(SyncSnapshotResponse.self, from: data)

        // 1. Upsert songs từ cloud (nếu máy chưa có bản local file thì lưu metadata streaming).
        for remoteSong in snapshot.songs {
            if let existing = try await songRepository.fetchById(remoteSong.id), existing.source == .local {
                continue
            }
            let source = SourceType(rawValue: remoteSong.source) ?? .youtube
            let resolvedVia = remoteSong.resolvedVia.flatMap(SourceType.init(rawValue:))
            let fallbackStream = remoteSong.streamUrl
                ?? remoteSong.youtubeVideoId.map { "https://www.youtube.com/watch?v=\($0)" }
            let record = SongRecord(
                id: remoteSong.id,
                source: source,
                resolvedVia: resolvedVia,
                title: remoteSong.title,
                artist: remoteSong.artist ?? "Không rõ nghệ sĩ",
                album: remoteSong.album,
                durationSec: remoteSong.durationSec ?? 0,
                thumbnailURL: remoteSong.thumbnailUrl,
                filePath: nil,
                streamURL: fallbackStream,
                streamExpiresAt: nil,
                youtubeVideoId: remoteSong.youtubeVideoId,
                addedAt: Date(timeIntervalSince1970: TimeInterval(remoteSong.updatedAt))
            )
            try await songRepository.upsert(record)
        }

        // 2. Gom danh sách bài hát theo playlist (bỏ qua mục đã xoá).
        var songsByPlaylist: [String: [RemotePlaylistSong]] = [:]
        for ps in snapshot.playlistSongs where ps.deletedAt == nil {
            songsByPlaylist[ps.playlistId, default: []].append(ps)
        }

        let docsURL = LocalFileScanner.documentsDirectory()
        var activeCount = 0

        for remotePlaylist in snapshot.playlists {
            if remotePlaylist.deletedAt != nil {
                try? await audioCacheManager.unpinPlaylist(remotePlaylist.id)
                try? await playlistRepository.delete(playlistId: remotePlaylist.id)
                continue
            }

            activeCount += 1
            let localPlaylist = PlaylistRecord(
                id: remotePlaylist.id,
                name: remotePlaylist.name,
                isOfflinePinned: remotePlaylist.isOfflinePinned != 0,
                createdAt: Date(timeIntervalSince1970: TimeInterval(remotePlaylist.createdAt))
            )
            try await playlistRepository.upsertFromSync(localPlaylist)

            let orderedIds = (songsByPlaylist[remotePlaylist.id] ?? [])
                .sorted { $0.position < $1.position }
                .map(\.songId)
            try await playlistRepository.replaceSongsFromSync(
                playlistId: remotePlaylist.id,
                orderedSongIds: orderedIds
            )

            if localPlaylist.isOfflinePinned, let onOfflineSongsToCache {
                let records = (try? await playlistRepository.fetchSongs(playlistId: localPlaylist.id)) ?? []
                let unified = records.compactMap { $0.toUnifiedSong(documentsURL: docsURL) }
                await onOfflineSongsToCache(unified, localPlaylist.id)
            }
        }

        return activeCount
    }

    private func loadTimestampMap(forKey key: String) -> [String: Int64] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Int64]) ?? [:]
    }

    // MARK: - DTOs

    private struct SyncUploadBody: Encodable {
        let songs: [RemoteSong]
        let playlists: [RemotePlaylist]
        let playlistSongs: [RemotePlaylistSong]
    }

    private struct SyncSnapshotResponse: Decodable {
        let serverTime: Int64
        let songs: [RemoteSong]
        let playlists: [RemotePlaylist]
        let playlistSongs: [RemotePlaylistSong]
    }

    private struct RemoteSong: Codable {
        let id: String
        let source: String
        let resolvedVia: String?
        let title: String
        let artist: String?
        let album: String?
        let durationSec: Double?
        let thumbnailUrl: String?
        let youtubeVideoId: String?
        let streamUrl: String?
        let updatedAt: Int64

        enum CodingKeys: String, CodingKey {
            case id, source, title, artist, album
            case resolvedVia = "resolved_via"
            case durationSec = "duration_sec"
            case thumbnailUrl = "thumbnail_url"
            case youtubeVideoId = "youtube_video_id"
            case streamUrl = "stream_url"
            case updatedAt = "updated_at"
        }
    }

    private struct RemotePlaylist: Codable {
        let id: String
        let name: String
        let isOfflinePinned: Int
        let createdAt: Int64
        let updatedAt: Int64
        let deletedAt: Int64?

        enum CodingKeys: String, CodingKey {
            case id, name
            case isOfflinePinned = "is_offline_pinned"
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case deletedAt = "deleted_at"
        }
    }

    private struct RemotePlaylistSong: Codable {
        let playlistId: String
        let songId: String
        let position: Int
        let updatedAt: Int64
        let deletedAt: Int64?

        enum CodingKeys: String, CodingKey {
            case position
            case playlistId = "playlist_id"
            case songId = "song_id"
            case updatedAt = "updated_at"
            case deletedAt = "deleted_at"
        }
    }
}
