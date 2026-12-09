import Foundation

/// Nguồn tìm kiếm nhạc local thông qua bảng FTS5 `songs_fts`.
struct LocalSearchProvider: MusicSearchProvider {
    let sourceName = "Local"
    let sourceType: SourceType = .local

    private let songRepository: SongRepository

    init(songRepository: SongRepository) {
        self.songRepository = songRepository
    }

    func search(query: String) async throws -> [UnifiedSong] {
        let docsURL = LocalFileScanner.documentsDirectory()
        let records = try await songRepository.searchFTS(query: query, source: .local, limit: 100)
        return records.compactMap { $0.toUnifiedSong(documentsURL: docsURL) }
    }
}
