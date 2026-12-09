@preconcurrency import AVFoundation
import CryptoKit
import Foundation

/// Quét file audio trong `Documents/EasilyListen/Music/`, đọc metadata và đồng bộ vào SQLite.
struct LocalFileScanner: Sendable {
    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "flac", "aiff", "caf"
    ]

    private let songRepository: SongRepository

    init(songRepository: SongRepository) {
        self.songRepository = songRepository
    }

    static func documentsDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    static func musicDirectory() -> URL {
        documentsDirectory()
            .appendingPathComponent("EasilyListen", isDirectory: true)
            .appendingPathComponent("Music", isDirectory: true)
    }

    /// Quét thư mục nhạc local, cập nhật vào SQLite và trả về danh sách bài hát.
    func scan() async throws -> [UnifiedSong] {
        let docsURL = Self.documentsDirectory()
        let musicURL = Self.musicDirectory()
        try FileManager.default.createDirectory(at: musicURL, withIntermediateDirectories: true)

        let discovered = Self.collectAudioFiles(in: musicURL, documentsURL: docsURL)
        var songs: [UnifiedSong] = []
        songs.reserveCapacity(discovered.count)

        for item in discovered {
            let songId = "local_" + Self.sha256Hex(item.relativePath)
            let metadata = await Self.extractMetadata(from: item.fileURL)
            let fallbackTitle = item.fileURL.deletingPathExtension().lastPathComponent

            let song = UnifiedSong(
                id: songId,
                title: metadata.title ?? fallbackTitle,
                artist: metadata.artist ?? "Thư viện cá nhân",
                album: metadata.album,
                duration: metadata.duration,
                thumbnailURL: nil,
                source: .local,
                playInfo: .localFile(item.fileURL),
                resolvedVia: nil
            )

            try await songRepository.upsert(song.toSongRecord(relativeFilePath: item.relativePath))
            songs.append(song)
        }

        return songs.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    /// Đọc danh sách nhạc local đã lưu sẵn trong SQLite (nhanh khi mở app).
    func loadCachedLocalSongs() async throws -> [UnifiedSong] {
        let docsURL = Self.documentsDirectory()
        let records = try await songRepository.fetchAll(source: .local)
        return records.compactMap { $0.toUnifiedSong(documentsURL: docsURL) }
    }

    // MARK: - Helpers

    private static func collectAudioFiles(
        in musicURL: URL,
        documentsURL: URL
    ) -> [(fileURL: URL, relativePath: String)] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: musicURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let basePath = documentsURL.standardizedFileURL.path
        var results: [(URL, String)] = []

        while let url = enumerator.nextObject() as? URL {
            let ext = url.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }

            let fullPath = url.standardizedFileURL.path
            let relative: String
            if fullPath.hasPrefix(basePath + "/") {
                relative = String(fullPath.dropFirst(basePath.count + 1))
            } else {
                relative = "EasilyListen/Music/" + url.lastPathComponent
            }
            results.append((url, relative))
        }

        return results
    }

    private static func extractMetadata(
        from url: URL
    ) async -> (title: String?, artist: String?, album: String?, duration: TimeInterval) {
        let asset = AVURLAsset(url: url)

        var durationSec: TimeInterval = 0
        if let cmDuration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(cmDuration)
            if seconds.isFinite && seconds > 0 {
                durationSec = seconds
            }
        }

        var title: String?
        var artist: String?
        var album: String?

        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                let value = try? await item.load(.stringValue)
                let cleaned = value?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let cleaned, !cleaned.isEmpty else { continue }

                switch key {
                case .commonKeyTitle:
                    if title == nil { title = cleaned }
                case .commonKeyArtist:
                    if artist == nil { artist = cleaned }
                case .commonKeyAlbumName:
                    if album == nil { album = cleaned }
                default:
                    break
                }
            }
        }

        return (title, artist, album, durationSec)
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
