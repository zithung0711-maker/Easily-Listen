import SwiftUI

/// Modifier dùng chung để gắn context menu ("Phát tiếp theo", "Thêm vào hàng đợi", "Thêm vào playlist...") cho mọi hàng bài hát.
struct SongContextMenuModifier: ViewModifier {
    let song: UnifiedSong
    @ObservedObject var player: AudioPlayerManager
    let onSelectAddToPlaylist: (UnifiedSong) -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                Haptics.light()
                player.playNext(song)
            } label: {
                Label("Phát tiếp theo", systemImage: "text.insert")
            }

            Button {
                Haptics.light()
                player.appendToQueue(song)
            } label: {
                Label("Thêm vào hàng đợi", systemImage: "text.append")
            }

            Button {
                Haptics.light()
                onSelectAddToPlaylist(song)
            } label: {
                Label("Thêm vào playlist...", systemImage: "plus.rectangle.on.folder")
            }
        }
    }
}

extension View {
    func songContextMenu(
        song: UnifiedSong,
        player: AudioPlayerManager,
        onAddToPlaylist: @escaping (UnifiedSong) -> Void
    ) -> some View {
        modifier(SongContextMenuModifier(
            song: song,
            player: player,
            onSelectAddToPlaylist: onAddToPlaylist
        ))
    }
}

/// Sheet chọn playlist (hoặc tạo nhanh playlist mới) để thêm bài hát hiện tại.
struct AddToPlaylistSheet: View {
    let song: UnifiedSong
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    @ObservedObject var syncService: PlaylistSyncService
    @ObservedObject var player: AudioPlayerManager

    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [PlaylistRecord] = []
    @State private var quickName = ""
    @State private var quickOfflinePinned = false

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()

                List {
                    Section("Tạo playlist mới") {
                        TextField("Tên playlist", text: $quickName)
                        Toggle("Lưu Offline (giữ vĩnh viễn)", isOn: $quickOfflinePinned)
                            .tint(AppTheme.accent)
                        Button {
                            let trimmed = quickName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            let pinned = quickOfflinePinned
                            Task {
                                if let created = try? await playlistRepository.create(name: trimmed, isOfflinePinned: pinned) {
                                    await addSong(to: created)
                                }
                            }
                        } label: {
                            Label("Tạo và thêm bài này", systemImage: "plus.circle.fill")
                                .foregroundStyle(AppTheme.accent)
                        }
                        .disabled(quickName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .listRowBackground(AppTheme.surface)

                    if !playlists.isEmpty {
                        Section("Chọn playlist có sẵn") {
                            ForEach(playlists) { playlist in
                                Button {
                                    Task {
                                        await addSong(to: playlist)
                                    }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name)
                                                .foregroundStyle(AppTheme.textPrimary)
                                            if playlist.isOfflinePinned {
                                                Text("Group Offline")
                                                    .font(.caption2)
                                                    .foregroundStyle(AppTheme.accent)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "plus")
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                }
                                .listRowBackground(AppTheme.surface)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Thêm vào playlist")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        dismiss()
                    }
                    .foregroundStyle(AppTheme.accent)
                }
            }
            .task {
                playlists = (try? await playlistRepository.fetchAll()) ?? []
            }
        }
        .preferredColorScheme(.dark)
    }

    private func addSong(to playlist: PlaylistRecord) async {
        let relPath: String?
        if case .localFile(let url) = song.playInfo {
            let docsPath = LocalFileScanner.documentsDirectory().standardizedFileURL.path
            let filePath = url.standardizedFileURL.path
            relPath = filePath.hasPrefix(docsPath + "/") ? String(filePath.dropFirst(docsPath.count + 1)) : nil
        } else {
            relPath = nil
        }

        try? await songRepository.upsert(song.toSongRecord(relativeFilePath: relPath))
        try? await playlistRepository.addSong(playlistId: playlist.id, songId: song.id)
        syncService.markPlaylistSongModified(playlistId: playlist.id, songId: song.id)
        syncService.markPlaylistModified(id: playlist.id)
        if playlist.isOfflinePinned {
            Task {
                await player.cacheSongForOfflinePlaylist(song, playlistId: playlist.id)
            }
        }
        Haptics.selection()
        player.toastMessage = "Đã thêm vào \"\(playlist.name)\""
        dismiss()
    }
}
