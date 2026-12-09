@preconcurrency import AVFoundation
import Foundation

enum RepeatMode: String, Sendable {
    case off
    case all
    case one
}

/// Trình phát nhạc trung tâm dùng `AVPlayer`, hỗ trợ phát nền, hàng đợi, sự kiện gián đoạn và ghi lịch sử.
@MainActor
final class AudioPlayerManager: ObservableObject {
    @Published private(set) var queue: [UnifiedSong] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var currentSong: UnifiedSong?
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isShuffleEnabled: Bool = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var isDownloading: Bool = false
    @Published private(set) var downloadProgress: Double = 0
    @Published private(set) var loadingSongId: String?
    @Published private(set) var lastFailedSong: UnifiedSong?
    @Published var errorMessage: String?
    @Published var toastMessage: String?

    private let historyService: HistoryService
    private let nowPlayingManager: NowPlayingManager
    private let audioCacheManager: AudioCacheManager
    private let youtubeResolver: YouTubeStreamResolver
    private let soundCloudResolver: SoundCloudStreamResolver
    private let searchService: UnifiedSearchService
    private let networkMonitor: NetworkMonitor

    private var player: AVPlayer?
    private var originalQueue: [UnifiedSong] = []
    private var prepareTask: Task<Void, Never>?
    private var timeObserverToken: Any?
    private var notificationTokens: [any NSObjectProtocol] = []
    private var isAudioSessionActive = false
    private var shouldResumeAfterInterruption = false

    init(
        historyService: HistoryService,
        nowPlayingManager: NowPlayingManager,
        audioCacheManager: AudioCacheManager,
        youtubeResolver: YouTubeStreamResolver,
        soundCloudResolver: SoundCloudStreamResolver,
        searchService: UnifiedSearchService,
        networkMonitor: NetworkMonitor
    ) {
        self.historyService = historyService
        self.nowPlayingManager = nowPlayingManager
        self.audioCacheManager = audioCacheManager
        self.youtubeResolver = youtubeResolver
        self.soundCloudResolver = soundCloudResolver
        self.searchService = searchService
        self.networkMonitor = networkMonitor
        setupRemoteCommands()
        setupAudioNotifications()
    }

    /// Thử phát lại bài streaming gần nhất bị lỗi mạng/extract.
    func retryLastFailedSong() {
        guard let song = lastFailedSong else { return }
        play(song: song, in: queue.isEmpty ? [song] : queue)
    }

    /// Phát một bài hát cụ thể kèm danh sách hàng đợi (mặc định chỉ gồm bài đó).
    func play(song: UnifiedSong, in newQueue: [UnifiedSong]? = nil, startAt startTime: TimeInterval? = nil) {
        let baseQueue = newQueue?.isEmpty == false ? newQueue! : [song]
        self.originalQueue = baseQueue
        if isShuffleEnabled, baseQueue.count > 1 {
            var rest = baseQueue.filter { $0.id != song.id }
            rest.shuffle()
            self.queue = [song] + rest
            self.currentIndex = 0
        } else {
            self.queue = baseQueue
            self.currentIndex = baseQueue.firstIndex(where: { $0.id == song.id }) ?? 0
        }
        startCurrentItem(startAt: startTime)
    }

    func toggleShuffle() {
        isShuffleEnabled.toggle()
        guard !queue.isEmpty, let active = currentSong ?? queue.first else { return }

        if isShuffleEnabled {
            var rest = queue.filter { $0.id != active.id }
            rest.shuffle()
            queue = [active] + rest
            currentIndex = 0
        } else if !originalQueue.isEmpty {
            queue = originalQueue
            currentIndex = queue.firstIndex(where: { $0.id == active.id }) ?? 0
        }
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off:
            repeatMode = .all
        case .all:
            repeatMode = .one
        case .one:
            repeatMode = .off
        }
    }

    func playNext(_ song: UnifiedSong) {
        guard !queue.isEmpty, currentSong != nil else {
            play(song: song, in: [song])
            return
        }
        let insertIndex = min(queue.count, currentIndex + 1)
        queue.insert(song, at: insertIndex)
        if !originalQueue.contains(where: { $0.id == song.id }) {
            originalQueue.append(song)
        }
        toastMessage = "Đã thêm vào Phát tiếp theo"
    }

    func appendToQueue(_ song: UnifiedSong) {
        guard !queue.isEmpty, currentSong != nil else {
            play(song: song, in: [song])
            return
        }
        queue.append(song)
        originalQueue.append(song)
        toastMessage = "Đã thêm vào hàng đợi"
    }

    func jumpToQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        historyService.flush(forceCompleted: false)
        currentIndex = index
        startCurrentItem(startAt: nil)
    }

    func removeFromQueue(at offsets: IndexSet) {
        guard !queue.isEmpty else { return }
        let activeId = currentSong?.id
        let removedCurrent = offsets.contains(currentIndex)
        for index in offsets.sorted(by: >) where queue.indices.contains(index) {
            queue.remove(at: index)
        }

        guard !queue.isEmpty else {
            originalQueue = []
            stop()
            return
        }

        if removedCurrent {
            currentIndex = min(currentIndex, queue.count - 1)
            startCurrentItem(startAt: nil)
        } else if let activeId, let updatedIndex = queue.firstIndex(where: { $0.id == activeId }) {
            currentIndex = updatedIndex
        }
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        guard !queue.isEmpty else { return }
        let activeId = currentSong?.id
        let moving = source.sorted().map { queue[$0] }
        var remaining: [UnifiedSong] = []
        var adjustedDest = destination

        for (index, item) in queue.enumerated() {
            if source.contains(index) {
                if index < destination {
                    adjustedDest -= 1
                }
            } else {
                remaining.append(item)
            }
        }
        let clampedDest = max(0, min(adjustedDest, remaining.count))
        remaining.insert(contentsOf: moving, at: clampedDest)
        queue = remaining

        if let activeId, let updatedIndex = queue.firstIndex(where: { $0.id == activeId }) {
            currentIndex = updatedIndex
        }
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        historyService.flush(forceCompleted: false)
        syncNowPlaying()
    }

    func resume() {
        guard currentSong != nil else { return }
        activateAudioSessionIfNeeded()
        player?.play()
        isPlaying = true
        syncNowPlaying()
    }

    /// Dừng hẳn phát nhạc và nhả AudioSession cho app khác.
    func stop() {
        prepareTask?.cancel()
        prepareTask = nil
        isDownloading = false
        downloadProgress = 0
        loadingSongId = nil
        historyService.flush(forceCompleted: false)
        detachTimeObserver()
        player?.pause()
        player = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        currentSong = nil
        deactivateAudioSessionIfNeeded()
        nowPlayingManager.update(song: nil, elapsed: 0, duration: 0, isPlaying: false)
    }

    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        currentTime = clamped
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncNowPlaying()
            }
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        let nextIndex = currentIndex + 1
        if nextIndex < queue.count {
            historyService.flush(forceCompleted: false)
            currentIndex = nextIndex
            startCurrentItem(startAt: nil)
        } else if repeatMode == .all {
            historyService.flush(forceCompleted: false)
            currentIndex = 0
            startCurrentItem(startAt: nil)
        } else {
            stop()
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        let prevIndex = max(0, currentIndex - 1)
        historyService.flush(forceCompleted: false)
        currentIndex = prevIndex
        startCurrentItem(startAt: nil)
    }

    /// Gọi khi app chuyển xuống nền để lưu ngay vị trí nghe.
    func handleEnterBackground() {
        historyService.flush(forceCompleted: false)
    }

    // MARK: - Playback Core

    private func startCurrentItem(startAt startTime: TimeInterval?, isAutoAdvance: Bool = false) {
        guard queue.indices.contains(currentIndex) else { return }
        let song = queue[currentIndex]

        prepareTask?.cancel()
        prepareTask = nil
        errorMessage = nil
        lastFailedSong = nil

        switch song.playInfo {
        case .localFile(let url):
            isDownloading = false
            downloadProgress = 0
            loadingSongId = nil
            guard FileManager.default.fileExists(atPath: url.path) else {
                errorMessage = "Không tìm thấy file âm thanh trên máy: \(song.title)"
                isPlaying = false
                return
            }
            beginPlayback(song: song, fileURL: url, startAt: startTime)

        case .streaming(let url, let expiresAt, let videoId, let sourceType):
            // Pre-buffer toàn bộ file về cache trước khi phát để đảm bảo mất mạng giữa bài vẫn phát hết.
            prepareTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.prepareAndPlayStreaming(
                    song: song,
                    streamURL: url,
                    expiresAt: expiresAt,
                    videoId: videoId,
                    sourceType: sourceType,
                    startAt: startTime,
                    isAutoAdvance: isAutoAdvance
                )
            }
        }
    }

    private func prepareAndPlayStreaming(
        song: UnifiedSong,
        streamURL: URL,
        expiresAt: Date?,
        videoId: String?,
        sourceType: SourceType,
        startAt startTime: TimeInterval?,
        isAutoAdvance: Bool
    ) async {
        if let cachedURL = await audioCacheManager.cachedFileURL(for: song.id) {
            guard !Task.isCancelled else { return }
            isDownloading = false
            downloadProgress = 0
            loadingSongId = nil
            beginPlayback(song: song, fileURL: cachedURL, startAt: startTime)
            return
        }

        guard networkMonitor.isConnected else {
            isDownloading = false
            downloadProgress = 0
            loadingSongId = nil
            lastFailedSong = song
            if isAutoAdvance {
                stop()
                toastMessage = "Mất kết nối, không thể phát bài tiếp"
            } else {
                toastMessage = "Không có kết nối mạng"
            }
            return
        }

        isDownloading = true
        loadingSongId = song.id
        downloadProgress = 0

        do {
            let localURL = try await resolveStreamAndCache(
                song: song,
                streamURL: streamURL,
                expiresAt: expiresAt,
                videoId: videoId,
                sourceType: sourceType,
                pinnedByPlaylistId: nil
            ) { [weak self] ratio in
                Task { @MainActor [weak self] in
                    guard let self, self.loadingSongId == song.id else { return }
                    self.downloadProgress = ratio
                }
            }

            try Task.checkCancellation()

            isDownloading = false
            downloadProgress = 0
            loadingSongId = nil
            beginPlayback(song: song, fileURL: localURL, startAt: startTime)
        } catch is CancellationError {
            if loadingSongId == song.id {
                isDownloading = false
                downloadProgress = 0
                loadingSongId = nil
            }
        } catch let scError as SoundCloudError {
            if loadingSongId == song.id {
                isDownloading = false
                downloadProgress = 0
                loadingSongId = nil
            }
            lastFailedSong = song
            if isAutoAdvance { stop() }
            toastMessage = scError.localizedDescription
        } catch {
            if loadingSongId == song.id {
                isDownloading = false
                downloadProgress = 0
                loadingSongId = nil
            }
            lastFailedSong = song
            if isAutoAdvance {
                stop()
                toastMessage = "Mất kết nối, không thể phát bài tiếp"
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Tải sẵn bài hát vào cache và pin theo playlist offline (dùng khi user thêm bài / bật Offline).
    func cacheSongForOfflinePlaylist(_ song: UnifiedSong, playlistId: String) async {
        if await audioCacheManager.isCached(songId: song.id) {
            try? await audioCacheManager.pinSong(songId: song.id, playlistId: playlistId)
            return
        }
        guard networkMonitor.isConnected else { return }

        switch song.playInfo {
        case .localFile:
            _ = try? await audioCacheManager.downloadAndCache(
                song: song,
                pinnedByPlaylistId: playlistId
            ) { _ in }
        case .streaming(let url, let expiresAt, let videoId, let sourceType):
            _ = try? await resolveStreamAndCache(
                song: song,
                streamURL: url,
                expiresAt: expiresAt,
                videoId: videoId,
                sourceType: sourceType,
                pinnedByPlaylistId: playlistId
            ) { _ in }
        }
    }

    private func resolveStreamAndCache(
        song: UnifiedSong,
        streamURL: URL,
        expiresAt: Date?,
        videoId: String?,
        sourceType: SourceType,
        pinnedByPlaylistId: String?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        var targetSong = song
        var targetURL = streamURL
        var targetExpiresAt = expiresAt
        var targetVideoId = videoId
        var targetSourceType = sourceType

        // Spotify metadata-only hoặc SoundCloud Go+ (SNIP) → resolve qua YouTube/SoundCloud trước khi lấy stream.
        if (song.resolvedVia == .youtube || song.source == .spotify) && targetVideoId == nil {
            let resolved = try await searchService.resolveViaOtherSource(
                title: song.title,
                artist: song.artist,
                preferredSource: .youtube
            )
            if case .streaming(let rUrl, let rExp, let rVid, let rSource) = resolved.playInfo {
                targetURL = rUrl
                targetExpiresAt = rExp
                targetVideoId = rVid
                targetSourceType = rSource
                targetSong = UnifiedSong(
                    id: song.id,
                    title: song.title,
                    artist: song.artist,
                    album: song.album,
                    duration: song.duration > 0 ? song.duration : resolved.duration,
                    thumbnailURL: song.thumbnailURL ?? resolved.thumbnailURL,
                    source: song.source,
                    playInfo: resolved.playInfo,
                    resolvedVia: resolved.source,
                    sourceNote: song.sourceNote
                )
            }
        }

        let resolvedStream: ResolvedAudioStream
        let isHLS: Bool

        if targetSourceType == .youtube {
            let needsExtract = (targetExpiresAt == nil) || (targetExpiresAt! <= Date().addingTimeInterval(60))
            if needsExtract {
                resolvedStream = try await youtubeResolver.resolveAudioStream(videoId: targetVideoId ?? "")
            } else {
                let ext = targetURL.pathExtension.isEmpty ? "m4a" : targetURL.pathExtension
                resolvedStream = ResolvedAudioStream(
                    url: targetURL,
                    expiresAt: targetExpiresAt ?? Date().addingTimeInterval(3600),
                    contentLength: nil,
                    fileExtension: ext
                )
            }
            isHLS = false
        } else if targetSourceType == .soundcloud {
            let scResult = try await soundCloudResolver.resolveStream(
                transcodingURL: targetURL,
                protocolHint: targetVideoId
            )
            resolvedStream = scResult.stream
            isHLS = scResult.isHLS
        } else {
            let ext = targetURL.pathExtension.isEmpty ? "m4a" : targetURL.pathExtension
            resolvedStream = ResolvedAudioStream(
                url: targetURL,
                expiresAt: targetExpiresAt ?? Date().addingTimeInterval(3600),
                contentLength: nil,
                fileExtension: ext
            )
            isHLS = targetURL.pathExtension.lowercased() == "m3u8"
        }

        try Task.checkCancellation()

        return try await audioCacheManager.downloadAndCache(
            song: targetSong,
            stream: resolvedStream,
            isHLS: isHLS,
            pinnedByPlaylistId: pinnedByPlaylistId,
            onProgress: onProgress
        )
    }

    private func beginPlayback(song: UnifiedSong, fileURL: URL, startAt startTime: TimeInterval?) {
        detachTimeObserver()
        activateAudioSessionIfNeeded()

        let asset = AVURLAsset(url: fileURL)
        let item = AVPlayerItem(asset: asset)

        if let existingPlayer = player {
            existingPlayer.replaceCurrentItem(with: item)
        } else {
            player = AVPlayer(playerItem: item)
            player?.automaticallyWaitsToMinimizeStalling = true
        }

        currentSong = song
        currentTime = max(0, startTime ?? 0)
        duration = song.duration
        historyService.beginTrack(songId: song.id)

        attachTimeObserver()

        if let startTime, startTime > 1 {
            let cmTime = CMTime(seconds: startTime, preferredTimescale: 600)
            player?.seek(to: cmTime)
        }

        player?.play()
        isPlaying = true
        syncNowPlaying()
    }

    private func attachTimeObserver() {
        guard let player, timeObserverToken == nil else { return }
        // Chu kỳ 0.5s để tiết kiệm pin hơn 0.1s nhưng vẫn mượt thanh tiến độ.
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let elapsed = CMTimeGetSeconds(time)
            Task { @MainActor [weak self] in
                self?.handlePeriodicTick(seconds: elapsed)
            }
        }
    }

    private func detachTimeObserver() {
        if let token = timeObserverToken, let player {
            player.removeTimeObserver(token)
        }
        timeObserverToken = nil
    }

    private func handlePeriodicTick(seconds: TimeInterval) {
        guard let song = currentSong, seconds.isFinite else { return }
        currentTime = max(0, seconds)

        if let itemDuration = player?.currentItem?.duration {
            let itemSec = CMTimeGetSeconds(itemDuration)
            if itemSec.isFinite && itemSec > 0 {
                duration = itemSec
            }
        }

        historyService.onProgress(songId: song.id, position: currentTime, duration: duration)
        syncNowPlaying()
    }

    private func handleItemDidPlayToEnd() {
        historyService.flush(forceCompleted: true)
        if repeatMode == .one {
            seek(to: 0)
            player?.play()
            isPlaying = true
            syncNowPlaying()
            return
        }

        if currentIndex + 1 < queue.count {
            currentIndex += 1
            startCurrentItem(startAt: nil, isAutoAdvance: true)
        } else if repeatMode == .all, !queue.isEmpty {
            currentIndex = 0
            startCurrentItem(startAt: nil, isAutoAdvance: true)
        } else {
            stop()
        }
    }

    // MARK: - Audio Session & Notifications

    private func activateAudioSessionIfNeeded() {
        guard !isAudioSessionActive else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            isAudioSessionActive = true
        } catch {
            errorMessage = "Không kích hoạt được phiên phát âm thanh: \(error.localizedDescription)"
        }
    }

    private func deactivateAudioSessionIfNeeded() {
        guard isAudioSessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            isAudioSessionActive = false
        } catch {
            isAudioSessionActive = false
        }
    }

    private func setupRemoteCommands() {
        nowPlayingManager.configure(handlers: NowPlayingManager.Handlers(
            onPlay: { [weak self] in self?.resume() },
            onPause: { [weak self] in self?.pause() },
            onTogglePlayPause: { [weak self] in self?.togglePlayPause() },
            onNext: { [weak self] in self?.next() },
            onPrevious: { [weak self] in self?.previous() },
            onSeek: { [weak self] time in self?.seek(to: time) }
        ))
    }

    private func setupAudioNotifications() {
        let nc = NotificationCenter.default

        let endToken = nc.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let endedItemId = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init)
            Task { @MainActor [weak self] in
                guard let self, let currentItem = self.player?.currentItem else { return }
                if let endedItemId, ObjectIdentifier(currentItem) == endedItemId {
                    self.handleItemDidPlayToEnd()
                }
            }
        }
        notificationTokens.append(endToken)

        let interruptionToken = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let userInfo = notification.userInfo
            let typeRaw = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }
        notificationTokens.append(interruptionToken)

        let routeToken = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard
                    let reasonRaw,
                    let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw),
                    reason == .oldDeviceUnavailable
                else {
                    return
                }
                self?.pause()
            }
        }
        notificationTokens.append(routeToken)
    }

    private func handleAudioInterruption(typeRaw: UInt?, optionsRaw: UInt?) {
        guard
            let typeRaw,
            let type = AVAudioSession.InterruptionType(rawValue: typeRaw)
        else {
            return
        }

        switch type {
        case .began:
            shouldResumeAfterInterruption = isPlaying
            pause()
        case .ended:
            if let optionsRaw {
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                if options.contains(.shouldResume) && shouldResumeAfterInterruption {
                    resume()
                }
            }
            shouldResumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func syncNowPlaying() {
        nowPlayingManager.update(
            song: currentSong,
            elapsed: currentTime,
            duration: duration,
            isPlaying: isPlaying
        )
    }
}
