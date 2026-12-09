import Foundation
import OrderedCollections
import os

enum SearchResolveError: Error, LocalizedError, Sendable {
    case noMatchingStream

    var errorDescription: String? {
        switch self {
        case .noMatchingStream:
            return "Không tìm thấy nguồn phát thay thế phù hợp."
        }
    }
}

struct UnifiedSearchOutput: Sendable {
    let songs: [UnifiedSong]
    let notice: String?
}

/// Điều phối tìm kiếm song song trên tất cả `MusicSearchProvider` và resolve chéo nguồn khi cần.
final class UnifiedSearchService: Sendable {
    private let providers: [any MusicSearchProvider]
    private let logger = Logger(subsystem: "com.personal.easilylisten", category: "UnifiedSearch")

    init(providers: [any MusicSearchProvider]) {
        self.providers = providers
    }

    func search(query: String, filter: SourceType? = nil) async -> [UnifiedSong] {
        await searchWithNotice(query: query, filter: filter).songs
    }

    /// Gọi song song mọi provider; trả về danh sách gộp + thông báo lỗi quan trọng (429/401) nếu có.
    func searchWithNotice(query: String, filter: SourceType? = nil) async -> UnifiedSearchOutput {
        let activeProviders: [any MusicSearchProvider]
        if let filter {
            activeProviders = providers.filter { $0.sourceType == filter }
        } else {
            activeProviders = providers
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || filter == .local || filter == nil else {
            return UnifiedSearchOutput(songs: [], notice: nil)
        }

        struct ProviderBatch: Sendable {
            let songs: [UnifiedSong]
            let notice: String?
        }

        var collected = OrderedSet<UnifiedSong>()
        var notices: [String] = []

        await withTaskGroup(of: ProviderBatch.self) { group in
            for provider in activeProviders {
                let providerName = provider.sourceName
                let explicitFilter = filter
                group.addTask { [logger] in
                    do {
                        let items = try await provider.search(query: trimmed)
                        return ProviderBatch(songs: items, notice: nil)
                    } catch is CancellationError {
                        return ProviderBatch(songs: [], notice: nil)
                    } catch let scError as SoundCloudError {
                        logger.warning("SoundCloud search notice: \(scError.localizedDescription, privacy: .public)")
                        return ProviderBatch(songs: [], notice: scError.localizedDescription)
                    } catch SpotifyError.missingCredentials {
                        if explicitFilter == .spotify {
                            return ProviderBatch(songs: [], notice: SpotifyError.missingCredentials.localizedDescription)
                        }
                        return ProviderBatch(songs: [], notice: nil)
                    } catch {
                        logger.warning("Provider \(providerName, privacy: .public) search failed: \(error.localizedDescription, privacy: .public)")
                        return ProviderBatch(songs: [], notice: nil)
                    }
                }
            }

            for await batch in group {
                for song in batch.songs {
                    collected.append(song)
                }
                if let notice = batch.notice {
                    notices.append(notice)
                }
            }
        }

        return UnifiedSearchOutput(songs: Array(collected), notice: notices.first)
    }

    /// Resolve stream phát thật từ nguồn thay thế (YouTube / SoundCloud) cho Spotify hoặc SoundCloud Go+ SNIP.
    func resolveViaOtherSource(
        title: String,
        artist: String,
        preferredSource: SourceType = .youtube
    ) async throws -> UnifiedSong {
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: String
        if cleanArtist.isEmpty || cleanArtist == "YouTube" || cleanArtist == "SoundCloud" || cleanArtist == "Spotify" {
            query = cleanTitle
        } else {
            query = "\(cleanArtist) \(cleanTitle)"
        }

        let candidateOrder: [SourceType] = preferredSource == .youtube
            ? [.youtube, .soundcloud]
            : [.soundcloud, .youtube]

        for sourceType in candidateOrder {
            guard let provider = providers.first(where: { $0.sourceType == sourceType }) else {
                continue
            }
            if let matches = try? await provider.search(query: query),
               let firstPlayable = matches.first(where: { $0.resolvedVia == nil }) {
                return firstPlayable
            }
        }

        throw SearchResolveError.noMatchingStream
    }
}
