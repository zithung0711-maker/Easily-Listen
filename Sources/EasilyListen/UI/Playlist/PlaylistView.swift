import SwiftUI

struct PlaylistView: View {
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    let audioCacheManager: AudioCacheManager
    @ObservedObject var syncService: PlaylistSyncService
    @ObservedObject var player: AudioPlayerManager

    @State private var playlists: [PlaylistRecord] = []
    @State private var isCreatePresented = false
    @State private var isSyncSheetPresented = false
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
                                syncService: syncService,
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
                                    syncService.markPlaylistDeleted(id: playlist.id)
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
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    isSyncSheetPresented = true
                } label: {
                    if syncService.isSyncing {
                        ProgressView().tint(AppTheme.accent)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }
            }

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
        .sheet(isPresented: $isSyncSheetPresented) {
            SyncSettingsSheet(syncService: syncService, player: player) {
                await reload()
            }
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
                    syncService.markPlaylistModified(id: target.id)
                    renamingPlaylist = nil
                    await reload()
                }
            }
            Button("Huỷ", role: .cancel) {
                renamingPlaylist = nil
            }
        }
        .refreshable {
            if syncService.isConfigured {
                await syncService.syncNow { songs, playlistId in
                    for song in songs {
                        await player.cacheSongForOfflinePlaylist(song, playlistId: playlistId)
                    }
                }
            }
            await reload()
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
                            if let created = try? await playlistRepository.create(name: name, isOfflinePinned: pinned) {
                                syncService.markPlaylistModified(id: created.id)
                            }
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
                syncService.markPlaylistDeleted(id: item.id)
            }
            await reload()
        }
    }
}

private struct SyncSettingsSheet: View {
    @ObservedObject var syncService: PlaylistSyncService
    @ObservedObject var player: AudioPlayerManager
    let onSynced: () async -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()

                Form {
                    Section("Cloudflare Worker Sync") {
                        TextField("https://easily-listen-sync....workers.dev", text: $syncService.syncBaseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        SecureField("SYNC_TOKEN", text: $syncService.syncToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .listRowBackground(AppTheme.surface)

                    Section("Đồng bộ Playlist") {
                        Button {
                            Haptics.light()
                            Task {
                                await syncService.syncNow { songs, playlistId in
                                    for song in songs {
                                        await player.cacheSongForOfflinePlaylist(song, playlistId: playlistId)
                                    }
                                }
                                await onSynced()
                            }
                        } label: {
                            HStack {
                                Text(syncService.isSyncing ? "Đang đồng bộ..." : "Đồng bộ ngay")
                                    .foregroundStyle(AppTheme.accent)
                                Spacer()
                                if syncService.isSyncing {
                                    ProgressView().tint(AppTheme.accent)
                                }
                            }
                        }
                        .disabled(syncService.isSyncing || !syncService.isConfigured)

                        if let lastSync = syncService.lastSyncDate {
                            Text("Lần cuối: \(lastSync.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }

                        if let status = syncService.statusMessage {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(AppTheme.textPrimary)
                        }
                    }
                    .listRowBackground(AppTheme.surface)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Đồng bộ Cloud")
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
}
