import SwiftUI

struct HistoryView: View {
    let historyRepository: HistoryRepository
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    @ObservedObject var syncService: PlaylistSyncService
    @ObservedObject var player: AudioPlayerManager

    @State private var continueEntries: [HistoryEntry] = []
    @State private var recentEntries: [HistoryEntry] = []
    @State private var mostPlayedEntries: [MostPlayedEntry] = []
    @State private var isLoading = false
    @State private var songForPlaylist: UnifiedSong?

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()

            if isLoading && continueEntries.isEmpty && recentEntries.isEmpty && mostPlayedEntries.isEmpty {
                ProgressView("Đang tải lịch sử...")
                    .tint(AppTheme.accent)
            } else if continueEntries.isEmpty && recentEntries.isEmpty && mostPlayedEntries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock")
                        .font(.system(size: 40))
                        .foregroundStyle(AppTheme.textSecondary)
                    Text("Chưa có lịch sử nghe")
                        .font(.headline)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("Bài hát sẽ xuất hiện sau khi bạn nghe hơn 10 giây.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            } else {
                let docsURL = LocalFileScanner.documentsDirectory()
                List {
                    if !continueEntries.isEmpty {
                        Section("Tiếp tục nghe") {
                            ForEach(continueEntries) { entry in
                                if let song = entry.song.toUnifiedSong(documentsURL: docsURL) {
                                    Button {
                                        Haptics.light()
                                        player.play(song: song, startAt: entry.positionSec)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(song.title)
                                                    .foregroundStyle(AppTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text("\(song.artist) • Dừng ở \(AppTheme.formatDuration(entry.positionSec))")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.accent)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Image(systemName: "play.circle")
                                                .foregroundStyle(AppTheme.accent)
                                        }
                                    }
                                    .songContextMenu(song: song, player: player) { selected in
                                        songForPlaylist = selected
                                    }
                                    .listRowBackground(AppTheme.surface)
                                }
                            }
                        }
                    }

                    if !recentEntries.isEmpty {
                        Section("Nghe gần đây") {
                            ForEach(recentEntries) { entry in
                                if let song = entry.song.toUnifiedSong(documentsURL: docsURL) {
                                    SongRowButton(song: song, isCurrent: player.currentSong?.id == song.id) {
                                        Haptics.light()
                                        player.play(song: song)
                                    }
                                    .songContextMenu(song: song, player: player) { selected in
                                        songForPlaylist = selected
                                    }
                                    .listRowBackground(AppTheme.surface)
                                }
                            }
                        }
                    }

                    if !mostPlayedEntries.isEmpty {
                        Section("Nghe nhiều nhất") {
                            ForEach(mostPlayedEntries) { entry in
                                if let song = entry.song.toUnifiedSong(documentsURL: docsURL) {
                                    Button {
                                        Haptics.light()
                                        player.play(song: song)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(song.title)
                                                    .foregroundStyle(AppTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text(song.artist)
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Text("\(entry.playCount) lượt")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(AppTheme.textSecondary)
                                        }
                                    }
                                    .songContextMenu(song: song, player: player) { selected in
                                        songForPlaylist = selected
                                    }
                                    .listRowBackground(AppTheme.surface)
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .navigationTitle("Lịch sử")
        .sheet(item: $songForPlaylist) { song in
            AddToPlaylistSheet(
                song: song,
                playlistRepository: playlistRepository,
                songRepository: songRepository,
                syncService: syncService,
                player: player
            )
        }
        .refreshable {
            await loadHistory()
        }
        .task {
            await loadHistory()
        }
    }

    private func loadHistory() async {
        isLoading = true
        async let cont = try? historyRepository.fetchContinueListening()
        async let recent = try? historyRepository.fetchRecent()
        async let top = try? historyRepository.fetchMostPlayed()

        continueEntries = await cont ?? []
        recentEntries = await recent ?? []
        mostPlayedEntries = await top ?? []
        isLoading = false
    }
}
