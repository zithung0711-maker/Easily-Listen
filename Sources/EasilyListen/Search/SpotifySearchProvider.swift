import Foundation

enum SpotifyError: Error, LocalizedError, Sendable {
    case missingCredentials
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingCredentials:
            return "Chưa cấu hình Spotify Client ID/Secret trong Config.plist."
        case .requestFailed(let message):
            return "Lỗi tìm kiếm Spotify: \(message)"
        }
    }
}

/// Quản lý OAuth Client Credentials cho Spotify Web API (đọc từ `Config.plist` không commit).
actor SpotifyTokenManager {
    private let session: URLSession
    private var cachedToken: String?
    private var tokenExpiresAt: Date = .distantPast

    init(session: URLSession = .shared) {
        self.session = session
    }

    func accessToken() async throws -> String {
        if let cachedToken, Date() < tokenExpiresAt.addingTimeInterval(-30) {
            return cachedToken
        }

        guard let credentials = Self.loadCredentials() else {
            throw SpotifyError.missingCredentials
        }

        let rawAuth = "\(credentials.clientId):\(credentials.clientSecret)"
        let encodedAuth = Data(rawAuth.utf8).base64EncodedString()

        guard let url = URL(string: "https://accounts.spotify.com/api/token") else {
            throw SpotifyError.requestFailed("URL không hợp lệ")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Basic \(encodedAuth)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("grant_type=client_credentials".utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw SpotifyError.requestFailed("HTTP \(code)")
        }

        let tokenResponse = try JSONDecoder().decode(TokenResponse.self, from: data)
        cachedToken = tokenResponse.accessToken
        tokenExpiresAt = Date().addingTimeInterval(TimeInterval(tokenResponse.expiresIn))
        return tokenResponse.accessToken
    }

    /// Ưu tiên đọc `Documents/EasilyListen/Config.plist` (dễ nạp qua app Tệp), sau đó mới tới `Bundle.main`.
    private static func loadCredentials() -> (clientId: String, clientSecret: String)? {
        let candidates: [URL?] = [
            LocalFileScanner.documentsDirectory()
                .appendingPathComponent("EasilyListen", isDirectory: true)
                .appendingPathComponent("Config.plist"),
            Bundle.main.url(forResource: "Config", withExtension: "plist")
        ]

        for candidate in candidates.compactMap({ $0 }) {
            guard
                let data = try? Data(contentsOf: candidate),
                let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else {
                continue
            }

            let clientId = (dict["SPOTIFY_CLIENT_ID"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let clientSecret = (dict["SPOTIFY_CLIENT_SECRET"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !clientId.isEmpty && !clientSecret.isEmpty {
                return (clientId, clientSecret)
            }
        }
        return nil
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let expiresIn: Int

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
        }
    }
}

/// Chỉ lấy metadata từ Spotify Web API; khi phát sẽ resolve âm thanh qua YouTube/SoundCloud.
struct SpotifySearchProvider: MusicSearchProvider {
    let sourceName = "Spotify"
    let sourceType: SourceType = .spotify

    private let tokenManager: SpotifyTokenManager
    private let searchCache: SearchCacheRepository
    private let session: URLSession

    init(
        tokenManager: SpotifyTokenManager,
        searchCache: SearchCacheRepository,
        session: URLSession = .shared
    ) {
        self.tokenManager = tokenManager
        self.searchCache = searchCache
        self.session = session
    }

    func search(query: String) async throws -> [UnifiedSong] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let cached = try? await searchCache.fetch(source: .spotify, query: trimmed), !cached.isEmpty {
            return cached
        }

        let token = try await tokenManager.accessToken()

        var components = URLComponents(string: "https://api.spotify.com/v1/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "type", value: "track"),
            URLQueryItem(name: "limit", value: "20")
        ]
        guard let url = components?.url else {
            throw SpotifyError.requestFailed("URL tìm kiếm không hợp lệ")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw SpotifyError.requestFailed("HTTP \(code)")
        }

        let decoded = try JSONDecoder().decode(SpotifySearchResponse.self, from: data)
        var songs: [UnifiedSong] = []
        songs.reserveCapacity(decoded.tracks.items.count)

        for track in decoded.tracks.items {
            let artistName = track.artists.map(\.name).joined(separator: ", ")
            let safeArtist = artistName.isEmpty ? "Spotify" : artistName
            let thumb = track.album?.images.first.flatMap { URL(string: $0.url) }
            let externalURL = track.externalUrls?["spotify"].flatMap(URL.init(string:))
                ?? URL(string: "https://open.spotify.com/track/\(track.id)")!

            songs.append(UnifiedSong(
                id: "spotify_\(track.id)",
                title: track.name,
                artist: safeArtist,
                album: track.album?.name,
                duration: TimeInterval(track.durationMs) / 1000.0,
                thumbnailURL: thumb,
                source: .spotify,
                playInfo: .streaming(
                    url: externalURL,
                    expiresAt: .distantPast,
                    videoId: nil,
                    sourceType: .youtube
                ),
                resolvedVia: .youtube,
                sourceNote: "Tìm thấy trên Spotify, phát qua YouTube"
            ))
        }

        if !songs.isEmpty {
            try? await searchCache.save(source: .spotify, query: trimmed, songs: songs)
        }
        return songs
    }

    // MARK: - Decodable DTOs

    private struct SpotifySearchResponse: Decodable {
        let tracks: TracksPage
    }

    private struct TracksPage: Decodable {
        let items: [SpotifyTrack]
    }

    private struct SpotifyTrack: Decodable {
        let id: String
        let name: String
        let durationMs: Int
        let artists: [SpotifyArtist]
        let album: SpotifyAlbum?
        let externalUrls: [String: String]?

        enum CodingKeys: String, CodingKey {
            case id, name, artists, album
            case durationMs = "duration_ms"
            case externalUrls = "external_urls"
        }
    }

    private struct SpotifyArtist: Decodable {
        let name: String
    }

    private struct SpotifyAlbum: Decodable {
        let name: String?
        let images: [SpotifyImage]
    }

    private struct SpotifyImage: Decodable {
        let url: String
    }
}
