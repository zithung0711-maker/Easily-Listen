import SwiftUI

struct PlayerView: View {
    @ObservedObject var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    @State private var isDraggingSlider = false
    @State private var dragPosition: TimeInterval = 0
    @State private var isQueuePresented = false

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()

                if let song = player.currentSong {
                    VStack(spacing: 24) {
                        Spacer()

                        CachedThumbnailView(
                            url: song.thumbnailURL,
                            size: 240,
                            cornerRadius: 20,
                            isCurrent: false
                        )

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

                        secondaryControlsSection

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
            .sheet(isPresented: $isQueuePresented) {
                QueueSheetView(player: player)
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
                Haptics.light()
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title)
                    .foregroundStyle(AppTheme.textPrimary)
            }

            Button {
                Haptics.medium()
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 68))
                    .foregroundStyle(AppTheme.accent)
            }

            Button {
                Haptics.light()
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title)
                    .foregroundStyle(AppTheme.textPrimary)
            }
        }
    }

    private var secondaryControlsSection: some View {
        HStack(spacing: 44) {
            Button {
                Haptics.selection()
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.isShuffleEnabled ? AppTheme.accent : AppTheme.textSecondary)
            }

            Button {
                Haptics.selection()
                player.cycleRepeatMode()
            } label: {
                Image(systemName: repeatIconName)
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? AppTheme.textSecondary : AppTheme.accent)
            }

            Button {
                Haptics.light()
                isQueuePresented = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "list.bullet")
                    Text("\(player.queue.count)")
                        .font(.caption.monospacedDigit())
                }
                .foregroundStyle(AppTheme.textSecondary)
            }
        }
        .padding(.top, 4)
    }

    private var repeatIconName: String {
        switch player.repeatMode {
        case .off, .all:
            return "repeat"
        case .one:
            return "repeat.1"
        }
    }
}

private struct QueueSheetView: View {
    @ObservedObject var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()

                if player.queue.isEmpty {
                    Text("Hàng đợi đang trống")
                        .foregroundStyle(AppTheme.textSecondary)
                } else {
                    List {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { index, song in
                            let isCurrent = index == player.currentIndex
                            Button {
                                Haptics.light()
                                player.jumpToQueueIndex(index)
                            } label: {
                                HStack(spacing: 12) {
                                    CachedThumbnailView(
                                        url: song.thumbnailURL,
                                        size: 40,
                                        isCurrent: isCurrent
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(song.title)
                                            .font(.body.weight(isCurrent ? .semibold : .regular))
                                            .foregroundStyle(isCurrent ? AppTheme.accent : AppTheme.textPrimary)
                                            .lineLimit(1)
                                        Text(song.artist)
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                            }
                            .listRowBackground(AppTheme.surface)
                        }
                        .onDelete { offsets in
                            player.removeFromQueue(at: offsets)
                        }
                        .onMove { source, destination in
                            player.moveInQueue(from: source, to: destination)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Hàng đợi (\(player.queue.count))")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !player.queue.isEmpty {
                        EditButton()
                            .foregroundStyle(AppTheme.accent)
                    }
                }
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
}
