import Foundation

enum SoundCloudError: Error, LocalizedError, Sendable {
    case connectionFailed
    case unauthorized
    case rateLimited
    case noPlayableStream

    var errorDescription: String? {
        switch self {
        case .connectionFailed:
            return "Không thể kết nối SoundCloud"
        case .unauthorized:
            return "Không thể kết nối SoundCloud (401)"
        case .rateLimited:
            return "Vui lòng đợi 1 phút"
        case .noPlayableStream:
            return "Bài hát SoundCloud này không có luồng phát khả dụng."
        }
    }
}

/// Quản lý `client_id` public của SoundCloud (tự extract runtime, cache UserDefaults, refresh khi 401, backoff 60s khi 429).
actor SoundCloudClientManager {
    private static let userDefaultsKey = "soundcloud_client_id"
    private let session: URLSession
    private var backoffUntil: Date?

    init(session: URLSession = .shared) {
        self.session = session
    }

    func cachedClientId() -> String? {
        let value = UserDefaults.standard.string(forKey: Self.userDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    func clearCachedClientId() {
        UserDefaults.standard.removeObject(forKey: Self.userDefaultsKey)
    }

    /// Gửi request GET tới SoundCloud API; tự động extract client_id nếu thiếu,
    /// retry ĐÚNG 1 lần khi gặp 401 và backoff 60 giây khi gặp 429.
    func performAuthenticatedGET(buildURL: (String) -> URL?) async throws -> Data {
        if let backoffUntil, Date() < backoffUntil {
            throw SoundCloudError.rateLimited
        }

        let initialClientId = try await resolveClientId(forceRefresh: false)
        guard let initialURL = buildURL(initialClientId) else {
            throw SoundCloudError.connectionFailed
        }

        let (data, statusCode) = try await fetchData(from: initialURL)
        if statusCode == 429 {
            backoffUntil = Date().addingTimeInterval(60)
            throw SoundCloudError.rateLimited
        }

        if statusCode == 401 {
            // Client_id đã bị rotate → lấy lại mới và retry đúng 1 lần.
            clearCachedClientId()
            let refreshedId = try await resolveClientId(forceRefresh: true)
            guard let retryURL = buildURL(refreshedId) else {
                throw SoundCloudError.connectionFailed
            }

            let (retryData, retryStatus) = try await fetchData(from: retryURL)
            if retryStatus == 429 {
                backoffUntil = Date().addingTimeInterval(60)
                throw SoundCloudError.rateLimited
            }
            if retryStatus == 401 {
                throw SoundCloudError.unauthorized
            }
            guard (200...299).contains(retryStatus) else {
                throw SoundCloudError.connectionFailed
            }
            return retryData
        }

        guard (200...299).contains(statusCode) else {
            throw SoundCloudError.connectionFailed
        }
        return data
    }

    func resolveClientId(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let cached = cachedClientId() {
            return cached
        }
        let extracted = try await extractClientIdFromWeb()
        UserDefaults.standard.set(extracted, forKey: Self.userDefaultsKey)
        return extracted
    }

    private func fetchData(from url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SoundCloudError.connectionFailed
        }
        return (data, http.statusCode)
    }

    private func extractClientIdFromWeb() async throws -> String {
        guard let homeURL = URL(string: "https://soundcloud.com") else {
            throw SoundCloudError.connectionFailed
        }
        let (htmlData, htmlStatus) = try await fetchData(from: homeURL)
        if htmlStatus == 429 {
            backoffUntil = Date().addingTimeInterval(60)
            throw SoundCloudError.rateLimited
        }
        guard (200...299).contains(htmlStatus) else {
            throw SoundCloudError.connectionFailed
        }

        let html = String(decoding: htmlData, as: UTF8.self)
        if let fromHTML = Self.extractClientId(fromText: html) {
            return fromHTML
        }

        // Quét các JS bundle từ a-v2.sndcdn.com (ưu tiên các file cuối trang nơi chứa app bundle).
        let scriptURLs = Self.extractScriptURLs(fromHTML: html).reversed().prefix(8)
        for scriptURL in scriptURLs {
            guard let (jsData, jsStatus) = try? await fetchData(from: scriptURL),
                  (200...299).contains(jsStatus) else {
                continue
            }
            let jsText = String(decoding: jsData, as: UTF8.self)
            if let found = Self.extractClientId(fromText: jsText) {
                return found
            }
        }

        throw SoundCloudError.connectionFailed
    }

    // MARK: - 3 Fallback Extractors (theo đúng thứ tự bắt buộc)

    static func extractClientId(fromText text: String) -> String? {
        // Fallback 1: client_id["' ]?\s*[:=]\s*["']([a-zA-Z0-9]{32})["']
        if let match = firstCapture(
            pattern: #"client_id["' ]?\s*[:=]\s*["']([a-zA-Z0-9]{32})["']"#,
            in: text
        ) {
            return match
        }

        // Fallback 2: apiClient\.id\s*=\s*["']([a-zA-Z0-9]{32})["']
        if let match = firstCapture(
            pattern: #"apiClient\.id\s*=\s*["']([a-zA-Z0-9]{32})["']"#,
            in: text
        ) {
            return match
        }

        // Fallback 3: Parse JSON từ window.__sc_hydration (__sc_hydration\s*=\s*(\[.*?\]);)
        if let jsonString = firstCapture(
            pattern: #"__sc_hydration\s*=\s*(\[.*?\]);"#,
            in: text,
            options: [.dotMatchesLineSeparators]
        ),
           let data = jsonString.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           let found = findClientIdInJSON(object) {
            return found
        }

        return nil
    }

    private static func extractScriptURLs(fromHTML html: String) -> [URL] {
        let pattern = #"https://a-v2\.sndcdn\.com/assets/[^"'\s<>]+\.js"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.matches(in: html, range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: html) else { return nil }
            return URL(string: String(html[swiftRange]))
        }
    }

    private static func firstCapture(
        pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard
            let match = regex.firstMatch(in: text, range: range),
            match.numberOfRanges > 1,
            let captureRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[captureRange])
    }

    private static func findClientIdInJSON(_ value: Any) -> String? {
        if let dict = value as? [String: Any] {
            if let candidate = dict["client_id"] as? String, isValidClientId(candidate) {
                return candidate
            }
            for nested in dict.values {
                if let found = findClientIdInJSON(nested) {
                    return found
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                if let found = findClientIdInJSON(item) {
                    return found
                }
            }
        }
        return nil
    }

    private static func isValidClientId(_ value: String) -> Bool {
        value.count == 32 && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

/// Giải mã URL stream thật (HLS `.m3u8` hoặc progressive) từ transcoding endpoint của SoundCloud.
struct SoundCloudStreamResolver: Sendable {
    private let clientManager: SoundCloudClientManager

    init(clientManager: SoundCloudClientManager) {
        self.clientManager = clientManager
    }

    func resolveStream(
        transcodingURL: URL,
        protocolHint: String?
    ) async throws -> (stream: ResolvedAudioStream, isHLS: Bool) {
        let data = try await clientManager.performAuthenticatedGET { clientId in
            guard var components = URLComponents(url: transcodingURL, resolvingAgainstBaseURL: false) else {
                return nil
            }
            var items = components.queryItems ?? []
            items.removeAll { $0.name == "client_id" }
            items.append(URLQueryItem(name: "client_id", value: clientId))
            components.queryItems = items
            return components.url
        }

        let decoded = try JSONDecoder().decode(StreamEndpointResponse.self, from: data)
        guard let urlString = decoded.url, let finalURL = URL(string: urlString) else {
            throw SoundCloudError.noPlayableStream
        }

        let isHLS = (protocolHint == "hls")
            || finalURL.pathExtension.lowercased() == "m3u8"
            || finalURL.absoluteString.lowercased().contains(".m3u8")

        let stream = ResolvedAudioStream(
            url: finalURL,
            expiresAt: Date().addingTimeInterval(3600),
            contentLength: nil,
            fileExtension: isHLS ? "m3u8" : (finalURL.pathExtension.isEmpty ? "mp3" : finalURL.pathExtension)
        )
        return (stream, isHLS)
    }

    private struct StreamEndpointResponse: Decodable {
        let url: String?
    }
}

/// Tìm kiếm nhạc từ SoundCloud API v2 dùng public web `client_id` + xử lý `SNIP` fallback YouTube.
struct SoundCloudSearchProvider: MusicSearchProvider {
    let sourceName = "SoundCloud"
    let sourceType: SourceType = .soundcloud

    private let clientManager: SoundCloudClientManager
    private let searchCache: SearchCacheRepository

    init(clientManager: SoundCloudClientManager, searchCache: SearchCacheRepository) {
        self.clientManager = clientManager
        self.searchCache = searchCache
    }

    func search(query: String) async throws -> [UnifiedSong] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let cached = try? await searchCache.fetch(source: .soundcloud, query: trimmed), !cached.isEmpty {
            return cached
        }

        let data = try await clientManager.performAuthenticatedGET { clientId in
            var components = URLComponents(string: "https://api-v2.soundcloud.com/search/tracks")
            components?.queryItems = [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "client_id", value: clientId)
            ]
            return components?.url
        }

        let response = try JSONDecoder().decode(SCSearchResponse.self, from: data)
        var songs: [UnifiedSong] = []
        songs.reserveCapacity(response.collection.count)

        for track in response.collection {
            let artist = track.user?.username?.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeArtist = (artist?.isEmpty == false) ? artist! : "SoundCloud"
            let durationSec = TimeInterval(track.duration ?? 0) / 1000.0
            let thumb = track.artworkUrl
                .map { $0.replacingOccurrences(of: "-large.", with: "-t300x300.") }
                .flatMap(URL.init(string:))

            // Bài Go+ only (policy == "SNIP"): không được phát preview 30s → đánh dấu fallback sang YouTube.
            if track.policy?.uppercased() == "SNIP" {
                guard let fallbackURL = track.permalinkUrl.flatMap(URL.init(string:))
                    ?? URL(string: "https://soundcloud.com") else {
                    continue
                }
                songs.append(UnifiedSong(
                    id: "soundcloud_\(track.id)",
                    title: track.title,
                    artist: safeArtist,
                    album: nil,
                    duration: durationSec,
                    thumbnailURL: thumb,
                    source: .soundcloud,
                    playInfo: .streaming(
                        url: fallbackURL,
                        expiresAt: .distantPast,
                        videoId: nil,
                        sourceType: .youtube
                    ),
                    resolvedVia: .youtube,
                    sourceNote: "Phát qua YouTube (bài gốc SoundCloud Go+)"
                ))
                continue
            }

            guard let transcoding = Self.selectBestTranscoding(from: track.media?.transcodings),
                  let transcodingURL = URL(string: transcoding.url) else {
                continue
            }

            let proto = transcoding.format?.protocolName?.lowercased() ?? "hls"
            songs.append(UnifiedSong(
                id: "soundcloud_\(track.id)",
                title: track.title,
                artist: safeArtist,
                album: nil,
                duration: durationSec,
                thumbnailURL: thumb,
                source: .soundcloud,
                // Dùng trường `videoId` để mang gợi ý protocol ("hls" / "progressive") cho SoundCloudStreamResolver.
                playInfo: .streaming(
                    url: transcodingURL,
                    expiresAt: .distantPast,
                    videoId: proto,
                    sourceType: .soundcloud
                ),
                resolvedVia: nil
            ))
        }

        if !songs.isEmpty {
            try? await searchCache.save(source: .soundcloud, query: trimmed, songs: songs)
        }
        return songs
    }

    private static func selectBestTranscoding(from transcodings: [SCTranscoding]?) -> SCTranscoding? {
        guard let transcodings, !transcodings.isEmpty else { return nil }
        // Ưu tiên HLS audio/mp4 (AAC) vì AVAssetDownloadURLSession và AVPlayer hỗ trợ tốt trên iOS.
        return transcodings.max { lhs, rhs in
            score(lhs) < score(rhs)
        }
    }

    private static func score(_ transcoding: SCTranscoding) -> Int {
        var value = 0
        let proto = transcoding.format?.protocolName?.lowercased() ?? ""
        let mime = transcoding.format?.mimeType?.lowercased() ?? ""
        if proto == "hls" { value += 100 }
        if proto == "progressive" { value += 50 }
        if mime.contains("mp4") || mime.contains("aac") { value += 30 }
        if mime.contains("mpeg") { value += 20 }
        return value
    }

    // MARK: - Decodable DTOs

    private struct SCSearchResponse: Decodable {
        let collection: [SCTrack]
    }

    private struct SCTrack: Decodable {
        let id: Int64
        let title: String
        let duration: Int64?
        let policy: String?
        let artworkUrl: String?
        let permalinkUrl: String?
        let user: SCUser?
        let media: SCMedia?

        enum CodingKeys: String, CodingKey {
            case id, title, duration, policy, user, media
            case artworkUrl = "artwork_url"
            case permalinkUrl = "permalink_url"
        }
    }

    private struct SCUser: Decodable {
        let username: String?
    }

    private struct SCMedia: Decodable {
        let transcodings: [SCTranscoding]?
    }

    private struct SCTranscoding: Decodable {
        let url: String
        let format: SCFormat?
    }

    private struct SCFormat: Decodable {
        let protocolName: String?
        let mimeType: String?

        enum CodingKeys: String, CodingKey {
            case protocolName = "protocol"
            case mimeType = "mime_type"
        }
    }
}
