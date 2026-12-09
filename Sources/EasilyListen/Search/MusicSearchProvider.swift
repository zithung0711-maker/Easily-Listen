import Foundation

/// Giao diện chuẩn cho mọi nguồn tìm kiếm nhạc (Local, YouTube, SoundCloud, Spotify...).
protocol MusicSearchProvider: Sendable {
    var sourceName: String { get }
    var sourceType: SourceType { get }
    func search(query: String) async throws -> [UnifiedSong]
}
