import SwiftUI

struct SearchView: View {
    let searchService: UnifiedSearchService
    @ObservedObject var player: AudioPlayerManager

    @State private var query = ""
    @State private var results: [UnifiedSong] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()

            VStack(spacing: 0) {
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
                             ? "Nhập tên bài hát, nghệ sĩ hoặc album"
                             : "Không tìm thấy bài hát phù hợp")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    Spacer()
                } else {
                    List {
                        ForEach(results) { song in
                            SongRowButton(song: song, isCurrent: player.currentSong?.id == song.id) {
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
        .searchable(text: $query, prompt: "Tìm trong thư viện...")
        .onChange(of: query) { _, newValue in
            scheduleSearch(for: newValue)
        }
        .task {
            if results.isEmpty {
                await executeSearch(for: query)
            }
        }
    }

    private func scheduleSearch(for text: String) {
        searchTask?.cancel()
        searchTask = Task {
            // Debounce >= 350ms để tránh truy vấn/gọi API liên tục khi gõ.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await executeSearch(for: text)
        }
    }

    private func executeSearch(for text: String) async {
        isSearching = true
        let found = await searchService.search(query: text)
        guard !Task.isCancelled else {
            isSearching = false
            return
        }
        results = found
        isSearching = false
    }
}
