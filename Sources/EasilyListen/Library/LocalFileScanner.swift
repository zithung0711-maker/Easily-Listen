@preconcurrency import AVFoundation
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
        // Pure-Swift FIPS 180-4 SHA-256 để tránh phụ thuộc symbol CryptoKit bị thiếu trên stub ipeddle.
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
        ]
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
        ]

        var message = Array(input.utf8)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while (message.count % 64) != 56 {
            message.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8((bitLength >> shift) & 0xff))
        }

        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
            (x >> n) | (x << (32 - n))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            for i in 0..<16 {
                let idx = chunkStart + i * 4
                w[i] = (UInt32(message[idx]) << 24)
                    | (UInt32(message[idx + 1]) << 16)
                    | (UInt32(message[idx + 2]) << 8)
                    | UInt32(message[idx + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]

            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                hh = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        return h.map { String(format: "%08x", $0) }.joined()
    }
}
