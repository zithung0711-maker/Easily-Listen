import Foundation
@preconcurrency import YouTubeKit

enum YouTubeStreamError: Error, LocalizedError, Sendable {
    case missingVideoId
    case noPlayableStream
    case extractionFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVideoId:
            return "Bài hát YouTube không có video ID hợp lệ."
        case .noPlayableStream:
            return "Không tìm thấy luồng âm thanh phù hợp từ YouTube."
        case .extractionFailed(let message):
            return "Không lấy được link phát YouTube: \(message)"
        }
    }
}

/// Kết quả extract stream audio từ YouTube (kèm hạn dùng và dung lượng nếu có).
struct ResolvedAudioStream: Sendable {
    let url: URL
    let expiresAt: Date
    let contentLength: Int?
    let fileExtension: String
}

/// Trích xuất URL audio chất lượng cao nhất tương thích AVPlayer từ video ID YouTube.
struct YouTubeStreamResolver: Sendable {
    func resolveAudioStream(videoId: String) async throws -> ResolvedAudioStream {
        guard !videoId.isEmpty else {
            throw YouTubeStreamError.missingVideoId
        }

        let response: VideoInfosWithDownloadFormatsResponse
        do {
            let model = YouTubeModel()
            response = try await VideoInfosWithDownloadFormatsResponse.sendThrowingRequest(
                youtubeModel: model,
                data: [.query: videoId]
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw YouTubeStreamError.extractionFailed(error.localizedDescription)
        }

        let audioFormats = response.downloadFormats
            .compactMap { $0 as? AudioOnlyFormat }
            .filter { $0.url != nil }

        // Ưu tiên audio/mp4 (AAC/m4a) vì AVPlayer hỗ trợ gốc trên iOS; tránh bản auto-dub nếu có bản gốc.
        let selectedAudio = audioFormats.max { lhs, rhs in
            Self.score(lhs) < Self.score(rhs)
        }

        if let best = selectedAudio, let url = best.url {
            let ext = Self.fileExtension(forMimeType: best.mimeType, fallback: "m4a")
            return ResolvedAudioStream(
                url: url,
                expiresAt: Self.parseExpiry(from: url),
                contentLength: best.contentLength,
                fileExtension: ext
            )
        }

        // Fallback sang format mp4 mặc định nếu video không trả adaptive audio-only.
        if let fallback = response.defaultFormats.first(where: {
            $0.url != nil && ($0.mimeType?.lowercased().contains("mp4") == true)
        }), let url = fallback.url {
            return ResolvedAudioStream(
                url: url,
                expiresAt: Self.parseExpiry(from: url),
                contentLength: fallback.contentLength,
                fileExtension: "mp4"
            )
        }

        throw YouTubeStreamError.noPlayableStream
    }

    private static func score(_ format: AudioOnlyFormat) -> Int {
        var points = 0
        let mime = format.mimeType?.lowercased() ?? ""
        if mime.contains("audio/mp4") {
            points += 10_000_000
        } else if mime.contains("mp4") {
            points += 5_000_000
        }
        if format.formatLocaleInfos?.isAutoDubbed != true {
            points += 1_000_000
        }
        if format.formatLocaleInfos?.isDefaultAudioFormat == true {
            points += 500_000
        }
        points += format.averageBitrate ?? 0
        return points
    }

    private static func fileExtension(forMimeType mimeType: String?, fallback: String) -> String {
        let lower = mimeType?.lowercased() ?? ""
        if lower.contains("audio/mp4") || lower.contains("m4a") {
            return "m4a"
        }
        if lower.contains("video/mp4") {
            return "mp4"
        }
        if lower.contains("webm") {
            return "webm"
        }
        return fallback
    }

    private static func parseExpiry(from url: URL) -> Date {
        if
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let expireString = components.queryItems?.first(where: { $0.name == "expire" })?.value,
            let expireSeconds = TimeInterval(expireString)
        {
            return Date(timeIntervalSince1970: expireSeconds)
        }
        // Mặc định an toàn 5 giờ nếu URL không có query `expire`.
        return Date().addingTimeInterval(5 * 3600)
    }
}

/// Tìm kiếm nhạc từ YouTube qua `YouTubeKit` (không cần API key), cache kết quả 7 ngày.
struct YouTubeSearchProvider: MusicSearchProvider {
    let sourceName = "YouTube"
    let sourceType: SourceType = .youtube

    private let searchCache: SearchCacheRepository

    init(searchCache: SearchCacheRepository) {
        self.searchCache = searchCache
    }

    func search(query: String) async throws -> [UnifiedSong] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let cached = try? await searchCache.fetch(source: .youtube, query: trimmed), !cached.isEmpty {
            return cached
        }

        let model = YouTubeModel()
        let response = try await SearchResponse.sendThrowingRequest(
            youtubeModel: model,
            data: [.query: trimmed]
        )

        var mapped: [UnifiedSong] = []
        for item in response.results.prefix(30) {
            guard let video = item as? YTVideo else { continue }
            guard let watchURL = URL(string: "https://www.youtube.com/watch?v=\(video.videoId)") else {
                continue
            }

            let durationSec = TimeInterval(
                video.timeLength.flatMap(YTVideo.timeStringToSeconds) ?? 0
            )
            let song = UnifiedSong(
                id: "youtube_\(video.videoId)",
                title: video.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "YouTube Audio",
                artist: video.channel?.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "YouTube",
                album: nil,
                duration: durationSec,
                thumbnailURL: video.thumbnails.last?.url,
                source: .youtube,
                // Đặt expiresAt = .distantPast để AudioPlayerManager biết cần extract stream thật khi user bấm phát.
                playInfo: .streaming(
                    url: watchURL,
                    expiresAt: .distantPast,
                    videoId: video.videoId,
                    sourceType: .youtube
                ),
                resolvedVia: nil
            )
            mapped.append(song)
        }

        if !mapped.isEmpty {
            try? await searchCache.save(source: .youtube, query: trimmed, songs: mapped)
        }
        return mapped
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
