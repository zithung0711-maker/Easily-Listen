import SwiftUI

struct PlayerView: View {
    @ObservedObject var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    @State private var isDraggingSlider = false
    @State private var dragPosition: TimeInterval = 0

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()

                if let song = player.currentSong {
                    VStack(spacing: 24) {
                        Spacer()

                        ZStack {
                            RoundedRectangle(cornerRadius: 20)
                                .fill(AppTheme.surface)
                                .frame(width: 240, height: 240)
                            Image(systemName: "music.note")
                                .font(.system(size: 72))
                                .foregroundStyle(AppTheme.accent)
                        }

                        VStack(spacing: 6) {
                            Text(song.title)
                                .font(.title2.bold())
                                .foregroundStyle(AppTheme.textPrimary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)

                            Text(song.artist)
                                .font(.body)
                                .foregroundStyle(AppTheme.textSecondary)
                                .lineLimit(1)

                            if let note = song.sourceNote {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.accent)
                            }

                            Text(song.source.displayName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(AppTheme.surfaceElevated, in: Capsule())
                                .foregroundStyle(AppTheme.textSecondary)
                                .padding(.top, 4)
                        }
                        .padding(.horizontal, 24)

                        progressSection

                        controlsSection

                        Spacer()
                    }
                    .padding(.vertical, 16)
                } else {
                    Text("Chưa có bài hát nào đang phát")
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        dismiss()
                    }
                    .foregroundStyle(AppTheme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var progressSection: some View {
        let maxDuration = max(player.duration, 1)
        let displayedTime = isDraggingSlider ? dragPosition : min(player.currentTime, maxDuration)

        return VStack(spacing: 6) {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { newValue in
                        dragPosition = newValue
                    }
                ),
                in: 0...maxDuration,
                onEditingChanged: { editing in
                    isDraggingSlider = editing
                    if !editing {
                        player.seek(to: dragPosition)
                    }
                }
            )
            .tint(AppTheme.accent)

            HStack {
                Text(AppTheme.formatDuration(displayedTime))
                Spacer()
                Text(AppTheme.formatDuration(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppTheme.textSecondary)
        }
        .padding(.horizontal, 24)
    }

    private var controlsSection: some View {
        HStack(spacing: 40) {
            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title)
                    .foregroundStyle(AppTheme.textPrimary)
            }

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 68))
                    .foregroundStyle(AppTheme.accent)
            }

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title)
                    .foregroundStyle(AppTheme.textPrimary)
            }
        }
    }
}
