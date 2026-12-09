import SwiftUI

struct PlaylistDetailView: View {
    @State var playlist: PlaylistRecord
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    let audioCacheManager: AudioCacheManager
    @ObservedObject var player: AudioPlayerManager

    @State private var songs: [UnifiedSong] = []
    @State private var isAddSongPresented = false
    @State private var librarySongs: [UnifiedSong] = []
    @State private var isOfflinePinned: Bool

    init(
        playlist: PlaylistRecord,
        playlistRepository: PlaylistRepository,
        songRepository: SongRepository,
        audioCacheManager: AudioCacheManager,
        player: AudioPlayerManager
    ) {
        self._playlist = State(initialValue: playlist)
        self.playlistRepository = playlistRepository
        self.songRepository = songRepository
        self.audioCacheManager = audioCacheManager
        self.player = player
        self._isOfflinePinned = State(initialValue: playlist.isOfflinePinned)
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()

            List {
                Section {
                    Toggle(isOn: $isOfflinePinned) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Offline")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppTheme.textPrimary)
                            Text("Giữ cache vĩnh viễn (không bị xoá sau 30 ngày)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                    .tint(AppTheme.accent)
                    .onChange(of: isOfflinePinned) { _, newValue in
                        Task {
                            await applyOfflinePinChange(isPinned: newValue)
                        }
                    }
                }
                .listRowBackground(AppTheme.surface)

                Section("Danh sách bài hát (\(songs.count))") {
                    if songs.isEmpty {
                        Text("Chưa có bài hát nào. Bấm + để thêm từ thư viện hoặc lịch sử đã nghe.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .listRowBackground(AppTheme.surface)
                    } else {
                        ForEach(songs) { song in
                            SongRowButton(
                                song: song,
                                isCurrent: player.currentSong?.id == song.id
                            ) {
                                player.play(song: song, in: songs)
                            }
                            .listRowBackground(AppTheme.surface)
                        }
                        .onDelete(perform: removeSongs)
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(playlist.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await loadAllKnownSongs()
                        isAddSongPresented = true
                    }
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $isAddSongPresented) {
            addSongSheet
        }
        .task {
            await reloadSongs()
        }
    }

    private var addSongSheet: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()
                if librarySongs.isEmpty {
                    Text("Chưa có bài hát nào trong cơ sở dữ liệu.")
                        .foregroundStyle(AppTheme.textSecondary)
                } else {
                    List {
                        ForEach(librarySongs) { song in
                            let alreadyInPlaylist = songs.contains(where: { $0.id == song.id })
                            Button {
                                guard !alreadyInPlaylist else { return }
                                Task {
                                    await addSongToPlaylist(song)
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(song.title)
                                            .foregroundStyle(AppTheme.textPrimary)
                                            .lineLimit(1)
                                        Text("\(song.artist) • \(song.source.displayName)")
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: alreadyInPlaylist ? "checkmark.circle.fill" : "plus.circle")
                                        .foregroundStyle(alreadyInPlaylist ? AppTheme.accent : AppTheme.textSecondary)
                                }
                            }
                            .listRowBackground(AppTheme.surface)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Thêm bài vào playlist")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        isAddSongPresented = false
                    }
                    .foregroundStyle(AppTheme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func reloadSongs() async {
        let docsURL = LocalFileScanner.documentsDirectory()
        let records = (try? await playlistRepository.fetchSongs(playlistId: playlist.id)) ?? []
        songs = records.compactMap { $0.toUnifiedSong(documentsURL: docsURL) }
    }

    private func loadAllKnownSongs() async {
        let docsURL = LocalFileScanner.documentsDirectory()
        let records = (try? await songRepository.fetchAll()) ?? []
        librarySongs = records.compactMap { $0.toUnifiedSong(documentsURL: docsURL) }
    }

    private func addSongToPlaylist(_ song: UnifiedSong) async {
        try? await playlistRepository.addSong(playlistId: playlist.id, songId: song.id)
        await reloadSongs()
        if isOfflinePinned {
            // Nếu playlist đang bật Offline → ghim và tự tải nền nếu bài chưa cache.
            await player.cacheSongForOfflinePlaylist(song, playlistId: playlist.id)
        }
    }

    private func removeSongs(at offsets: IndexSet) {
        let removed = offsets.map { songs[$0] }
        Task {
            for song in removed {
                try? await playlistRepository.removeSong(playlistId: playlist.id, songId: song.id)
                // Bỏ khỏi group offline → xoá pinned_by_playlist_id để bài quay lại rule 30 ngày.
                try? await audioCacheManager.unpinSong(songId: song.id)
            }
            await reloadSongs()
        }
    }

    private func applyOfflinePinChange(isPinned: Bool) async {
        try? await playlistRepository.setOfflinePinned(playlistId: playlist.id, isPinned: isPinned)
        if isPinned {
            for song in songs {
                await player.cacheSongForOfflinePlaylist(song, playlistId: playlist.id)
            }
        } else {
            try? await audioCacheManager.unpinPlaylist(playlist.id)
        }
    }
}
