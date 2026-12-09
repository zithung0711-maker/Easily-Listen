import SwiftUI

struct RootTabView: View {
    let localScanner: LocalFileScanner
    let searchService: UnifiedSearchService
    let historyRepository: HistoryRepository
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    let audioCacheManager: AudioCacheManager
    @ObservedObject var syncService: PlaylistSyncService
    @ObservedObject var networkMonitor: NetworkMonitor
    @ObservedObject var player: AudioPlayerManager

    @State private var isPlayerPresented = false

    var body: some View {
        ZStack(alignment: .top) {
            TabView {
                NavigationStack {
                    LibraryView(
                        localScanner: localScanner,
                        playlistRepository: playlistRepository,
                        songRepository: songRepository,
                        audioCacheManager: audioCacheManager,
                        syncService: syncService,
                        player: player
                    )
                }
                .safeAreaInset(edge: .bottom) {
                    miniPlayerInset
                }
                .tabItem {
                    Label("Thư viện", systemImage: "music.note.list")
                }

                NavigationStack {
                    SearchView(
                        searchService: searchService,
                        playlistRepository: playlistRepository,
                        songRepository: songRepository,
                        syncService: syncService,
                        player: player
                    )
                }
                .safeAreaInset(edge: .bottom) {
                    miniPlayerInset
                }
                .tabItem {
                    Label("Tìm kiếm", systemImage: "magnifyingglass")
                }

                NavigationStack {
                    PlaylistView(
                        playlistRepository: playlistRepository,
                        songRepository: songRepository,
                        audioCacheManager: audioCacheManager,
                        syncService: syncService,
                        player: player
                    )
                }
                .safeAreaInset(edge: .bottom) {
                    miniPlayerInset
                }
                .tabItem {
                    Label("Playlist", systemImage: "rectangle.stack")
                }

                NavigationStack {
                    HistoryView(
                        historyRepository: historyRepository,
                        playlistRepository: playlistRepository,
                        songRepository: songRepository,
                        syncService: syncService,
                        player: player
                    )
                }
                .safeAreaInset(edge: .bottom) {
                    miniPlayerInset
                }
                .tabItem {
                    Label("Lịch sử", systemImage: "clock.arrow.circlepath")
                }
            }
            .tint(AppTheme.accent)
            .preferredColorScheme(.dark)

            VStack(spacing: 6) {
                if !networkMonitor.isConnected {
                    HStack(spacing: 6) {
                        Image(systemName: "wifi.slash")
                            .font(.caption2)
                        Text("Đang ngoại tuyến • Chỉ phát được bài đã cache")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AppTheme.surfaceElevated, in: Capsule())
                }

                if let toast = player.toastMessage {
                    SearchErrorToast(message: toast) {
                        player.toastMessage = nil
                    }
                }
            }
            .padding(.top, 4)
        }
        .task(id: player.toastMessage) {
            guard player.toastMessage != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled {
                player.toastMessage = nil
            }
        }
        .sheet(isPresented: $isPlayerPresented) {
            PlayerView(player: player)
        }
        .alert(
            "Lỗi phát nhạc",
            isPresented: Binding(
                get: { player.errorMessage != nil },
                set: { if !$0 { player.errorMessage = nil } }
            )
        ) {
            if player.lastFailedSong != nil {
                Button("Thử lại") {
                    player.retryLastFailedSong()
                }
            }
            Button("Đóng", role: .cancel) {
                player.errorMessage = nil
            }
        } message: {
            Text(player.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var miniPlayerInset: some View {
        if player.isDownloading || player.currentSong != nil {
            VStack(spacing: 6) {
                if player.isDownloading {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(AppTheme.accent)
                        Text("Đang tải offline \(Int(player.downloadProgress * 100))%...")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 12)
                }

                if let song = player.currentSong {
                    MiniPlayerBar(song: song, isPlaying: player.isPlaying, onTap: {
                        isPlayerPresented = true
                    }, onTogglePlayPause: {
                        player.togglePlayPause()
                    }, onNext: {
                        player.next()
                    })
                    .padding(.horizontal, 12)
                }
            }
            .padding(.bottom, 6)
        }
    }
}

private struct MiniPlayerBar: View {
    let song: UnifiedSong
    let isPlaying: Bool
    let onTap: () -> Void
    let onTogglePlayPause: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CachedThumbnailView(url: song.thumbnailURL, size: 42, isCurrent: true)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(action: onTogglePlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.textPrimary)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)

            Button(action: onNext) {
                Image(systemName: "forward.fill")
                    .font(.body)
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(AppTheme.surfaceElevated, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}
