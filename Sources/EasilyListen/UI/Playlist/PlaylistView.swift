import SwiftUI

struct PlaylistView: View {
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    let audioCacheManager: AudioCacheManager
    @ObservedObject var player: AudioPlayerManager

    @State private var playlists: [PlaylistRecord] = []
    @State private var isCreatePresented = false
    @State private var newName = ""
    @State private var newIsOfflinePinned = false
    @State private var renamingPlaylist: PlaylistRecord?
    @State private var renameText = ""

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()

            if playlists.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 42))
                        .foregroundStyle(AppTheme.accent)
                    Text("Chưa có playlist nào")
                        .font(.headline)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("Tạo playlist hoặc nhóm Offline để ghim bài hát vĩnh viễn trên máy.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button {
                        isCreatePresented = true
                    } label: {
                        Text("Tạo playlist")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(AppTheme.accent, in: Capsule())
                            .foregroundStyle(AppTheme.background)
                    }
                    .padding(.top, 4)
                }
                .padding()
            } else {
                List {
                    ForEach(playlists) { playlist in
                        NavigationLink {
                            PlaylistDetailView(
                                playlist: playlist,
                                playlistRepository: playlistRepository,
                                songRepository: songRepository,
                                audioCacheManager: audioCacheManager,
                                player: player
                            )
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: playlist.isOfflinePinned ? "arrow.down.circle.fill" : "music.note.list")
                                    .foregroundStyle(playlist.isOfflinePinned ? AppTheme.accent : AppTheme.textSecondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(AppTheme.textPrimary)
                                    if playlist.isOfflinePinned {
                                        Text("Group Offline • Pin vĩnh viễn")
                                            .font(.caption2)
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                }
                            }
                        }
                        .contextMenu {
                            Button {
                                renamingPlaylist = playlist
                                renameText = playlist.name
                            } label: {
                                Label("Đổi tên", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                Task {
                                    try? await audioCacheManager.unpinPlaylist(playlist.id)
                                    try? await playlistRepository.delete(playlistId: playlist.id)
                                    await reload()
                                }
                            } label: {
                                Label("Xoá playlist", systemImage: "trash")
                            }
                        }
                        .listRowBackground(AppTheme.surface)
                    }
                    .onDelete(perform: deletePlaylists)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .navigationTitle("Playlist")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isCreatePresented = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $isCreatePresented) {
            createSheet
        }
        .alert(
            "Đổi tên playlist",
            isPresented: Binding(
                get: { renamingPlaylist != nil },
                set: { if !$0 { renamingPlaylist = nil } }
            )
        ) {
            TextField("Tên mới", text: $renameText)
            Button("Lưu") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let target = renamingPlaylist, !trimmed.isEmpty else { return }
                Task {
                    try? await playlistRepository.rename(playlistId: target.id, name: trimmed)
                    renamingPlaylist = nil
                    await reload()
                }
            }
            Button("Huỷ", role: .cancel) {
                renamingPlaylist = nil
            }
        }
        .task {
            await reload()
        }
    }

    private var createSheet: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()
                Form {
                    Section("Thông tin playlist") {
                        TextField("Tên playlist", text: $newName)
                        Toggle("Lưu Offline (giữ vĩnh viễn)", isOn: $newIsOfflinePinned)
                            .tint(AppTheme.accent)
                    }
                    .listRowBackground(AppTheme.surface)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Playlist mới")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") {
                        resetDraft()
                        isCreatePresented = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Tạo") {
                        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let pinned = newIsOfflinePinned
                        guard !name.isEmpty else { return }
                        Task {
                            _ = try? await playlistRepository.create(name: name, isOfflinePinned: pinned)
                            await reload()
                            resetDraft()
                            isCreatePresented = false
                        }
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func resetDraft() {
        newName = ""
        newIsOfflinePinned = false
    }

    private func reload() async {
        playlists = (try? await playlistRepository.fetchAll()) ?? []
    }

    private func deletePlaylists(at offsets: IndexSet) {
        let targets = offsets.map { playlists[$0] }
        Task {
            for item in targets {
                try? await audioCacheManager.unpinPlaylist(item.id)
                try? await playlistRepository.delete(playlistId: item.id)
            }
            await reload()
        }
    }
}
