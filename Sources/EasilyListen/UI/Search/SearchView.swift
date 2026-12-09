import SwiftUI

struct SearchView: View {
    let searchService: UnifiedSearchService
    @ObservedObject var player: AudioPlayerManager

    @State private var query = ""
    @State private var selectedFilter: SourceType? = nil
    @State private var results: [UnifiedSong] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        ZStack {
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
                             ? "Nhập tên bài hát hoặc nghệ sĩ (Local, YouTube)"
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
                                player.play(song: song, in: results)
                            }
                            .listRowBackground(AppTheme.surface)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .navigationTitle("Tìm kiếm")
        .searchable(text: $query, prompt: "Tìm bài hát (Local, YouTube)...")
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
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func filterChip(title: String, filter: SourceType?) -> some View {
        let isSelected = selectedFilter == filter
        return Button {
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
                // Debounce >= 350ms để tránh gọi YouTube liên tục khi đang gõ.
                try? await Task.sleep(for: .milliseconds(350))
            }
            guard !Task.isCancelled else { return }
            await executeSearch(for: text, filter: filter)
        }
    }

    private func executeSearch(for text: String, filter: SourceType?) async {
        isSearching = true
        let found = await searchService.search(query: text, filter: filter)
        guard !Task.isCancelled else {
            isSearching = false
            return
        }
        results = found
        isSearching = false
    }
}
