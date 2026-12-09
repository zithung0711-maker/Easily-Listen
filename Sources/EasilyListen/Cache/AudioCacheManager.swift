import Foundation

/// Phân loại nguồn tải audio cho `AudioCacheManager`.
enum AudioSource: Sendable {
    case progressive(URL)
    case hls(URL)
    case localFile(URL)
}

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

/// Quản lý tải file audio về cache (progressive & HLS), pin theo playlist offline và dọn cache quá 30 ngày.
actor AudioCacheManager {
    private let cacheRepository: CacheRepository
    private let songRepository: SongRepository
    private let hlsDownloader = HLSAssetDownloader()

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

    /// Kiểm tra nhanh bài hát đã có trong cache vật lý hay chưa (không cập nhật `last_played_at`).
    func isCached(songId: String) async -> Bool {
        guard let record = try? await cacheRepository.fetch(songId: songId) else {
            return false
        }
        return Self.resolveStoredURL(for: record.cachePath) != nil
    }

    /// Kiểm tra bài hát đã có file/gói `.movpkg` cache hợp lệ chưa; nếu có thì cập nhật `last_played_at`.
    func cachedFileURL(for songId: String) async -> URL? {
        guard let record = try? await cacheRepository.fetch(songId: songId) else {
            return nil
        }

        guard let resolvedURL = Self.resolveStoredURL(for: record.cachePath) else {
            try? await cacheRepository.delete(songId: songId)
            return nil
        }

        try? await cacheRepository.touchLastPlayed(songId: songId, at: Date())
        return resolvedURL
    }

    /// Điểm vào thống nhất cho M3: tải local copy, progressive (YouTube/SC) hoặc HLS (SoundCloud `.m3u8`).
    func downloadAndCache(
        song: UnifiedSong,
        stream: ResolvedAudioStream? = nil,
        isHLS: Bool = false,
        pinnedByPlaylistId: String? = nil,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        switch song.playInfo {
        case .localFile(let localURL):
            return try await copyLocalToCache(localURL, song: song, pinnedByPlaylistId: pinnedByPlaylistId)

        case .streaming(let fallbackURL, let expiresAt, let videoId, let sourceType):
            let resolved = stream ?? ResolvedAudioStream(
                url: fallbackURL,
                expiresAt: expiresAt ?? Date().addingTimeInterval(3600),
                contentLength: nil,
                fileExtension: fallbackURL.pathExtension.isEmpty ? "m4a" : fallbackURL.pathExtension
            )

            let shouldUseHLS = isHLS || Self.looksLikeHLS(url: resolved.url, sourceType: sourceType)
            if shouldUseHLS {
                return try await downloadHLS(
                    song: song,
                    stream: resolved,
                    videoId: videoId,
                    pinnedByPlaylistId: pinnedByPlaylistId,
                    onProgress: onProgress
                )
            }

            return try await downloadProgressive(
                song: song,
                stream: resolved,
                pinnedByPlaylistId: pinnedByPlaylistId,
                onProgress: onProgress
            )
        }
    }

    /// Giữ backward-compatible cho M2 caller.
    func downloadStreaming(
        song: UnifiedSong,
        stream: ResolvedAudioStream,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await downloadAndCache(song: song, stream: stream, isHLS: false, onProgress: onProgress)
    }

    /// Xoá các bài cache quá `olderThanDays` (mặc định 30 ngày) và không thuộc playlist offline nào.
    @discardableResult
    func cleanupExpired(olderThanDays: Int = 30) async -> Int {
        let cutoff = Date().addingTimeInterval(-Double(olderThanDays) * 86_400)
        guard let expired = try? await cacheRepository.fetchExpiredUnpinned(olderThan: cutoff) else {
            return 0
        }

        var removedCount = 0
        for record in expired {
            if let fileURL = Self.resolveStoredURL(for: record.cachePath) {
                try? FileManager.default.removeItem(at: fileURL)
            }
            try? await cacheRepository.delete(songId: record.songId)
            removedCount += 1
        }
        return removedCount
    }

    func pinSong(songId: String, playlistId: String) async throws {
        try await cacheRepository.setPinned(songId: songId, playlistId: playlistId)
    }

    func unpinSong(songId: String) async throws {
        try await cacheRepository.setPinned(songId: songId, playlistId: nil)
    }

    func unpinPlaylist(_ playlistId: String) async throws {
        try await cacheRepository.unpinAll(playlistId: playlistId)
    }

    // MARK: - Download Implementations

    private func copyLocalToCache(
        _ sourceURL: URL,
        song: UnifiedSong,
        pinnedByPlaylistId: String?
    ) async throws -> URL {
        let dir = try Self.ensureCacheDirectory()
        let safeId = Self.sanitizeFileName(song.id)
        let ext = sourceURL.pathExtension.isEmpty ? "mp3" : sourceURL.pathExtension
        let relativePath = "EasilyListen/Audio/\(safeId).\(ext)"
        let destinationURL = dir.appendingPathComponent("\(safeId).\(ext)")

        let fm = FileManager.default
        if !fm.fileExists(atPath: destinationURL.path) {
            try fm.copyItem(at: sourceURL, to: destinationURL)
        }
        Self.excludeFromBackup(destinationURL)

        let size = Self.itemSize(at: destinationURL)
        let now = Date()
        try await cacheRepository.upsert(AudioCacheRecord(
            songId: song.id,
            cachePath: relativePath,
            fileSizeBytes: size,
            downloadedAt: now,
            lastPlayedAt: now,
            pinnedByPlaylistId: pinnedByPlaylistId
        ))
        return destinationURL
    }

    private func downloadProgressive(
        song: UnifiedSong,
        stream: ResolvedAudioStream,
        pinnedByPlaylistId: String?,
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
            request.setValue("bytes=0-\(contentLength)", forHTTPHeaderField: "Range")
        }

        let downloadedURL = try await Self.performProgressiveDownload(
            request: request,
            destinationURL: destinationURL,
            onProgress: onProgress
        )

        Self.excludeFromBackup(downloadedURL)
        let size = Self.itemSize(at: downloadedURL)
        try await persistDownloadedMetadata(
            song: song,
            stream: stream,
            videoId: Self.extractVideoId(from: song),
            storedRelativePath: relativePath,
            fileSize: size,
            pinnedByPlaylistId: pinnedByPlaylistId
        )
        return downloadedURL
    }

    private func downloadHLS(
        song: UnifiedSong,
        stream: ResolvedAudioStream,
        videoId: String?,
        pinnedByPlaylistId: String?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let localHLSURL = try await hlsDownloader.downloadHLS(
            url: stream.url,
            title: song.title,
            onProgress: onProgress
        )
        Self.excludeFromBackup(localHLSURL)

        let storedPath = Self.makeStoredPath(for: localHLSURL)
        let size = Self.itemSize(at: localHLSURL)
        try await persistDownloadedMetadata(
            song: song,
            stream: stream,
            videoId: videoId,
            storedRelativePath: storedPath,
            fileSize: size,
            pinnedByPlaylistId: pinnedByPlaylistId
        )
        return localHLSURL
    }

    private func persistDownloadedMetadata(
        song: UnifiedSong,
        stream: ResolvedAudioStream,
        videoId: String?,
        storedRelativePath: String,
        fileSize: Int64,
        pinnedByPlaylistId: String?
    ) async throws {
        let now = Date()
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
                videoId: videoId,
                sourceType: song.playInfo.sourceType
            ),
            resolvedVia: song.resolvedVia,
            sourceNote: song.sourceNote
        )

        try? await songRepository.upsert(updatedSong.toSongRecord(addedAt: now))
        try await cacheRepository.upsert(AudioCacheRecord(
            songId: song.id,
            cachePath: storedRelativePath,
            fileSizeBytes: fileSize,
            downloadedAt: now,
            lastPlayedAt: now,
            pinnedByPlaylistId: pinnedByPlaylistId
        ))
    }

    // MARK: - Helpers

    private static func looksLikeHLS(url: URL, sourceType: SourceType) -> Bool {
        if url.pathExtension.lowercased() == "m3u8" { return true }
        if sourceType == .soundcloud && url.absoluteString.lowercased().contains("m3u8") {
            return true
        }
        return false
    }

    private static func resolveStoredURL(for storedPath: String) -> URL? {
        let fm = FileManager.default
        let cacheCandidate = cachesRootDirectory().appendingPathComponent(storedPath)
        if fm.fileExists(atPath: cacheCandidate.path) {
            return cacheCandidate
        }

        let homeCandidate = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(storedPath)
        if fm.fileExists(atPath: homeCandidate.path) {
            return homeCandidate
        }

        if storedPath.hasPrefix("/"), fm.fileExists(atPath: storedPath) {
            return URL(fileURLWithPath: storedPath)
        }
        return nil
    }

    private static func makeStoredPath(for url: URL) -> String {
        let cachesPath = cachesRootDirectory().standardizedFileURL.path
        let filePath = url.standardizedFileURL.path
        if filePath.hasPrefix(cachesPath + "/") {
            return String(filePath.dropFirst(cachesPath.count + 1))
        }

        let homePath = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL.path
        if filePath.hasPrefix(homePath + "/") {
            return String(filePath.dropFirst(homePath.count + 1))
        }
        return filePath
    }

    private static func ensureCacheDirectory() throws -> URL {
        let dir = audioCacheDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        excludeFromBackup(dir)
        return dir
    }

    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
    }

    private static func itemSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }

        // Gói `.movpkg` của HLS là một thư mục chứa nhiều segment.
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        while let fileURL = enumerator.nextObject() as? URL {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
            if let size = values?.fileSize {
                total += Int64(size)
            }
        }
        return total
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

    private static func performProgressiveDownload(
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
