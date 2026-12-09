import SwiftUI

@main
struct EasilyListenApp: App {
    @Environment(\.scenePhase) private var scenePhase

    private let database: Database
    private let historyRepository: HistoryRepository
    private let localScanner: LocalFileScanner
    private let searchService: UnifiedSearchService
    @StateObject private var player: AudioPlayerManager

    init() {
        let db = Database()
        let songRepo = SongRepository(database: db)
        let historyRepo = HistoryRepository(database: db)
        let historyService = HistoryService(repository: historyRepo)
        let nowPlaying = NowPlayingManager()

        self.database = db
        self.historyRepository = historyRepo
        self.localScanner = LocalFileScanner(songRepository: songRepo)
        self.searchService = UnifiedSearchService(providers: [
            LocalSearchProvider(songRepository: songRepo)
        ])
        self._player = StateObject(wrappedValue: AudioPlayerManager(
            historyService: historyService,
            nowPlayingManager: nowPlaying
        ))
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(
                localScanner: localScanner,
                searchService: searchService,
                historyRepository: historyRepository,
                player: player
            )
            .task {
                try? await database.prepare()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                player.handleEnterBackground()
            }
        }
    }
}
