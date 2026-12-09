import SwiftUI

struct SearchView: View {
    let searchService: UnifiedSearchService
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    @ObservedObject var syncService: PlaylistSyncService
    @ObservedObject var player: AudioPlayerManager

    @State private var query = ""
    @State private var selectedFilter: SourceType? = nil
    @State private var results: [UnifiedSong] = []
    @State private var isSearching = false
    @State private var searchNotice: String? = nil
    @State private var searchTask: Task<Void, Never>?
    @State private var songForPlaylist: UnifiedSong?

    var body: some View {
        ZStack(alignment: .top) {
            AppTheme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                filterBar

                if isSearching {
                    ProgressView()
                        .tint(AppTheme.accent)
                        .padding(.vertical, 8)
                }

                if results.isEmpty && !isSearching {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 36))
                            .foregroundStyle(AppTheme.textSecondary)
                        Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? "Nhập tên bài hát hoặc nghệ sĩ (Local, YouTube, SoundCloud, Spotify)"
                             : "Không tìm thấy bài hát phù hợp")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    Spacer()
                } else {
                    List {
                        ForEach(results) { song in
                            let isSongDownloading = player.isDownloading && player.loadingSongId == song.id
                            SongRowButton(
                                song: song,
                                isCurrent: player.currentSong?.id == song.id,
                                isDownloading: isSongDownloading,
                                downloadProgress: isSongDownloading ? player.downloadProgress : 0
                            ) {
                                Haptics.light()
                                player.play(song: song, in: results)
                            }
                            .songContextMenu(song: song, player: player) { selected in
                                songForPlaylist = selected
                            }
                            .listRowBackground(AppTheme.surface)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }

            if let notice = searchNotice {
                SearchErrorToast(message: notice) {
                    searchNotice = nil
                }
                .padding(.top, 52)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .navigationTitle("Tìm kiếm")
        .searchable(text: $query, prompt: "Tìm bài hát (Local, YT, SC, Spotify)...")
        .sheet(item: $songForPlaylist) { song in
            AddToPlaylistSheet(
                song: song,
                playlistRepository: playlistRepository,
                songRepository: songRepository,
                syncService: syncService,
                player: player
            )
        }
        .onChange(of: query) { _, newValue in
            scheduleSearch(for: newValue, filter: selectedFilter)
        }
        .onChange(of: selectedFilter) { _, newFilter in
            scheduleSearch(for: query, filter: newFilter, immediate: true)
        }
        .task {
            if results.isEmpty {
                await executeSearch(for: query, filter: selectedFilter)
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: "Tất cả", filter: nil)
                filterChip(title: "Local", filter: .local)
                filterChip(title: "YouTube", filter: .youtube)
                filterChip(title: "SoundCloud", filter: .soundcloud)
                filterChip(title: "Spotify", filter: .spotify)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func filterChip(title: String, filter: SourceType?) -> some View {
        let isSelected = selectedFilter == filter
        return Button {
            Haptics.selection()
            selectedFilter = filter
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? AppTheme.accent : AppTheme.surface, in: Capsule())
                .foregroundStyle(isSelected ? AppTheme.background : AppTheme.textSecondary)
        }
        .buttonStyle(.plain)
    }

    private func scheduleSearch(for text: String, filter: SourceType?, immediate: Bool = false) {
        searchTask?.cancel()
        searchTask = Task {
            if !immediate {
                // Debounce >= 350ms để giảm request và tránh 429 rate limit.
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled else { return }
            await executeSearch(for: text, filter: filter)
        }
    }

    private func executeSearch(for text: String, filter: SourceType?) async {
        isSearching = true
        let output = await searchService.searchWithNotice(query: text, filter: filter)
        guard !Task.isCancelled else {
            isSearching = false
            return
        }
        results = output.songs
        searchNotice = output.notice
        isSearching = false
    }
}
