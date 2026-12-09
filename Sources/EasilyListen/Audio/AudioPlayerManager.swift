@preconcurrency import AVFoundation
import Foundation

/// Trình phát nhạc trung tâm dùng `AVPlayer`, hỗ trợ phát nền, hàng đợi, sự kiện gián đoạn và ghi lịch sử.
@MainActor
final class AudioPlayerManager: ObservableObject {
    @Published private(set) var queue: [UnifiedSong] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var currentSong: UnifiedSong?
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published var errorMessage: String?

    private let historyService: HistoryService
    private let nowPlayingManager: NowPlayingManager

    private var player: AVPlayer?
    private var timeObserverToken: Any?
    private var notificationTokens: [any NSObjectProtocol] = []
    private var isAudioSessionActive = false
    private var shouldResumeAfterInterruption = false

    init(historyService: HistoryService, nowPlayingManager: NowPlayingManager) {
        self.historyService = historyService
        self.nowPlayingManager = nowPlayingManager
        setupRemoteCommands()
        setupAudioNotifications()
    }

    /// Phát một bài hát cụ thể kèm danh sách hàng đợi (mặc định chỉ gồm bài đó).
    func play(song: UnifiedSong, in newQueue: [UnifiedSong]? = nil, startAt startTime: TimeInterval? = nil) {
        let resolvedQueue = newQueue?.isEmpty == false ? newQueue! : [song]
        self.queue = resolvedQueue
        self.currentIndex = resolvedQueue.firstIndex(where: { $0.id == song.id }) ?? 0
        startCurrentItem(startAt: startTime)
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
        guard nextIndex < queue.count else {
            stop()
            return
        }
        historyService.flush(forceCompleted: false)
        currentIndex = nextIndex
        startCurrentItem(startAt: nil)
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

    private func startCurrentItem(startAt startTime: TimeInterval?) {
        guard queue.indices.contains(currentIndex) else { return }
        let song = queue[currentIndex]

        let playableURL: URL
        switch song.playInfo {
        case .localFile(let url):
            guard FileManager.default.fileExists(atPath: url.path) else {
                errorMessage = "Không tìm thấy file âm thanh trên máy: \(song.title)"
                isPlaying = false
                return
            }
            playableURL = url
        case .streaming(let url, _, _, _):
            playableURL = url
        }

        errorMessage = nil
        detachTimeObserver()

        activateAudioSessionIfNeeded()

        let asset = AVURLAsset(url: playableURL)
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
        if currentIndex + 1 < queue.count {
            currentIndex += 1
            startCurrentItem(startAt: nil)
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
