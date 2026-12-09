import Foundation
import OrderedCollections
import os

/// Điều phối tìm kiếm song song trên tất cả `MusicSearchProvider`.
final class UnifiedSearchService: Sendable {
    private let providers: [any MusicSearchProvider]
    private let logger = Logger(subsystem: "com.personal.easilylisten", category: "UnifiedSearch")

    init(providers: [any MusicSearchProvider]) {
        self.providers = providers
    }

    /// Gọi song song mọi provider; lỗi ở một nguồn không làm hỏng kết quả các nguồn khác.
    func search(query: String, filter: SourceType? = nil) async -> [UnifiedSong] {
        let activeProviders: [any MusicSearchProvider]
        if let filter {
            activeProviders = providers.filter { $0.sourceType == filter }
        } else {
            activeProviders = providers
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || filter == .local || filter == nil else {
            return []
        }

        var collected = OrderedSet<UnifiedSong>()

        await withTaskGroup(of: [UnifiedSong].self) { group in
            for provider in activeProviders {
                let providerName = provider.sourceName
                group.addTask { [logger] in
                    do {
                        return try await provider.search(query: trimmed)
                    } catch is CancellationError {
                        return []
                    } catch {
                        logger.warning("Provider \(providerName, privacy: .public) search failed: \(error.localizedDescription, privacy: .public)")
                        return []
                    }
                }
            }

            for await batch in group {
                for song in batch {
                    collected.append(song)
                }
            }
        }

        return Array(collected)
    }
}
