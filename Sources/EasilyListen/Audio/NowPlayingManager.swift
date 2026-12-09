import Foundation
@preconcurrency import MediaPlayer

/// Đồng bộ thông tin phát lên Lock Screen / Control Center và xử lý điều khiển từ tai nghe/Bluetooth.
@MainActor
final class NowPlayingManager {
    struct Handlers: Sendable {
        var onPlay: @MainActor () -> Void
        var onPause: @MainActor () -> Void
        var onTogglePlayPause: @MainActor () -> Void
        var onNext: @MainActor () -> Void
        var onPrevious: @MainActor () -> Void
        var onSeek: @MainActor (TimeInterval) -> Void
    }

    private var isConfigured = false
    private var handlers: Handlers?

    func configure(handlers: Handlers) {
        self.handlers = handlers
        guard !isConfigured else { return }
        isConfigured = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onPlay()
            }
            return .success
        }

        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onPause()
            }
            return .success
        }

        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onTogglePlayPause()
            }
            return .success
        }

        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onNext()
            }
            return .success
        }

        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onPrevious()
            }
            return .success
        }

        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = positionEvent.positionTime
            Task { @MainActor [weak self] in
                self?.handlers?.onSeek(targetTime)
            }
            return .success
        }
    }

    /// Cập nhật metadata và tiến độ hiện tại cho MPNowPlayingInfoCenter.
    func update(
        song: UnifiedSong?,
        elapsed: TimeInterval,
        duration: TimeInterval,
        isPlaying: Bool
    ) {
        guard let song else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsed),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]

        if let album = song.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
