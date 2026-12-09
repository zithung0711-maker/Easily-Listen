import Foundation

enum AudioCacheError: Error, LocalizedError, Sendable {
    case invalidResponse
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Phản hồi tải âm thanh không hợp lệ."
        case .downloadFailed(let message):
            return "Không tải được file âm thanh: \(message)"
        }
    }
}

/// Quản lý tải toàn bộ file audio về `Caches/EasilyListen/Audio/` trước khi phát (pre-buffer).
actor AudioCacheManager {
    private let cacheRepository: CacheRepository
    private let songRepository: SongRepository

    init(cacheRepository: CacheRepository, songRepository: SongRepository) {
        self.cacheRepository = cacheRepository
        self.songRepository = songRepository
    }

    static func cachesRootDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }

    static func audioCacheDirectory() -> URL {
        cachesRootDirectory()
            .appendingPathComponent("EasilyListen", isDirectory: true)
            .appendingPathComponent("Audio", isDirectory: true)
    }

    /// Kiểm tra bài hát đã có file cache hợp lệ trên máy chưa; nếu có thì cập nhật `last_played_at`.
    func cachedFileURL(for songId: String) async -> URL? {
        guard let record = try? await cacheRepository.fetch(songId: songId) else {
            return nil
        }

        let fileURL = Self.cachesRootDirectory().appendingPathComponent(record.cachePath)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            // File đã bị hệ điều hành xoá khi thiếu dung lượng → dọn record cũ.
            try? await cacheRepository.delete(songId: songId)
            return nil
        }

        try? await cacheRepository.touchLastPlayed(songId: songId, at: Date())
        return fileURL
    }

    /// Tải toàn bộ file audio streaming về `Caches/EasilyListen/Audio/` và lưu vào `audio_cache`.
    func downloadStreaming(
        song: UnifiedSong,
        stream: ResolvedAudioStream,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let dir = try Self.ensureCacheDirectory()
        let safeId = Self.sanitizeFileName(song.id)
        let ext = stream.fileExtension.isEmpty ? "m4a" : stream.fileExtension
        let relativePath = "EasilyListen/Audio/\(safeId).\(ext)"
        let destinationURL = dir.appendingPathComponent("\(safeId).\(ext)")

        var request = URLRequest(url: stream.url)
        request.timeoutInterval = 30
        if let contentLength = stream.contentLength, contentLength > 0 {
            // YouTubeKit khuyến nghị gắn header Range để tránh bị YouTube bóp băng thông tải audio-only.
            request.setValue("bytes=0-\(contentLength)", forHTTPHeaderField: "Range")
        }

        let downloadedURL = try await Self.performDownload(
            request: request,
            destinationURL: destinationURL,
            onProgress: onProgress
        )

        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = downloadedURL
        try? mutableURL.setResourceValues(resourceValues)

        let attrs = try? FileManager.default.attributesOfItem(atPath: downloadedURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let now = Date()

        // Đồng bộ bảng `songs` và `audio_cache` để phát lại offline và hiển thị lịch sử.
        let updatedSong = UnifiedSong(
            id: song.id,
            title: song.title,
            artist: song.artist,
            album: song.album,
            duration: song.duration,
            thumbnailURL: song.thumbnailURL,
            source: song.source,
            playInfo: .streaming(
                url: stream.url,
                expiresAt: stream.expiresAt,
                videoId: Self.extractVideoId(from: song),
                sourceType: song.playInfo.sourceType
            ),
            resolvedVia: song.resolvedVia,
            sourceNote: song.sourceNote
        )

        try? await songRepository.upsert(updatedSong.toSongRecord(addedAt: now))
        try await cacheRepository.upsert(AudioCacheRecord(
            songId: song.id,
            cachePath: relativePath,
            fileSizeBytes: fileSize,
            downloadedAt: now,
            lastPlayedAt: now,
            pinnedByPlaylistId: nil
        ))

        return downloadedURL
    }

    // MARK: - Helpers

    private static func ensureCacheDirectory() throws -> URL {
        let dir = audioCacheDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)
        return dir
    }

    private static func sanitizeFileName(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return String(value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }

    private static func extractVideoId(from song: UnifiedSong) -> String? {
        if case .streaming(_, _, let videoId, _) = song.playInfo {
            return videoId
        }
        return nil
    }

    private static func performDownload(
        request: URLRequest,
        destinationURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let bridge = ProgressDownloadBridge(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: bridge, delegateQueue: nil)
        let task = session.downloadTask(with: request)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                bridge.start(task: task, session: session, continuation: continuation)
                task.resume()
            }
        } onCancel: {
            bridge.cancel()
        }
    }
}

/// Cầu nối thread-safe chuyển callback `URLSessionDownloadDelegate` sang async/await kèm tiến độ %.
private final class ProgressDownloadBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destinationURL: URL
    private let onProgress: @Sendable (Double) -> Void

    private var continuation: CheckedContinuation<URL, Error>?
    private weak var session: URLSession?
    private weak var task: URLSessionDownloadTask?
    private var lastReportedProgress: Double = -1

    init(destinationURL: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(
        task: URLSessionDownloadTask,
        session: URLSession,
        continuation: CheckedContinuation<URL, Error>
    ) {
        lock.lock()
        self.task = task
        self.session = session
        self.continuation = continuation
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let activeTask = task
        lock.unlock()
        activeTask?.cancel()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        lock.lock()
        let shouldReport = (ratio - lastReportedProgress) >= 0.02 || ratio >= 1.0
        if shouldReport {
            lastReportedProgress = ratio
        }
        lock.unlock()

        if shouldReport {
            onProgress(ratio)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(AudioCacheError.downloadFailed("HTTP \(http.statusCode)")))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            onProgress(1.0)
            finish(with: .success(destinationURL))
        } catch {
            finish(with: .failure(AudioCacheError.downloadFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(with: .failure(CancellationError()))
        } else {
            finish(with: .failure(AudioCacheError.downloadFailed(error.localizedDescription)))
        }
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        lock.unlock()

        activeSession?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }
}
