import SwiftUI

@main
struct EasilyListenApp: App {
    @Environment(\.scenePhase) private var scenePhase

    private let database: Database
    private let historyRepository: HistoryRepository
    private let playlistRepository: PlaylistRepository
    private let songRepository: SongRepository
    private let audioCacheManager: AudioCacheManager
    private let cacheCleanupService: CacheCleanupService
    private let localScanner: LocalFileScanner
    private let searchService: UnifiedSearchService
    @StateObject private var syncService: PlaylistSyncService
    @StateObject private var networkMonitor: NetworkMonitor
    @StateObject private var player: AudioPlayerManager

    init() {
        let db = Database()
        let songRepo = SongRepository(database: db)
        let historyRepo = HistoryRepository(database: db)
        let playlistRepo = PlaylistRepository(database: db)
        let cacheRepo = CacheRepository(database: db)
        let searchCacheRepo = SearchCacheRepository(database: db)
        let historyService = HistoryService(repository: historyRepo)
        let nowPlaying = NowPlayingManager()
        let cacheManager = AudioCacheManager(cacheRepository: cacheRepo, songRepository: songRepo)
        let cleanupService = CacheCleanupService(audioCacheManager: cacheManager)

        let youtubeResolver = YouTubeStreamResolver()
        let scClientManager = SoundCloudClientManager()
        let scResolver = SoundCloudStreamResolver(clientManager: scClientManager)
        let spotifyTokenManager = SpotifyTokenManager()

        let unifiedSearch = UnifiedSearchService(providers: [
            LocalSearchProvider(songRepository: songRepo),
            YouTubeSearchProvider(searchCache: searchCacheRepo),
            SoundCloudSearchProvider(clientManager: scClientManager, searchCache: searchCacheRepo),
            SpotifySearchProvider(tokenManager: spotifyTokenManager, searchCache: searchCacheRepo)
        ])

        let netMonitor = NetworkMonitor()
        let sync = PlaylistSyncService(
            playlistRepository: playlistRepo,
            songRepository: songRepo,
            audioCacheManager: cacheManager
        )

        self.database = db
        self.historyRepository = historyRepo
        self.playlistRepository = playlistRepo
        self.songRepository = songRepo
        self.audioCacheManager = cacheManager
        self.cacheCleanupService = cleanupService
        self.localScanner = LocalFileScanner(songRepository: songRepo)
        self.searchService = unifiedSearch
        self._syncService = StateObject(wrappedValue: sync)
        self._networkMonitor = StateObject(wrappedValue: netMonitor)
        self._player = StateObject(wrappedValue: AudioPlayerManager(
            historyService: historyService,
            nowPlayingManager: nowPlaying,
            audioCacheManager: cacheManager,
            youtubeResolver: youtubeResolver,
            soundCloudResolver: scResolver,
            searchService: unifiedSearch,
            networkMonitor: netMonitor
        ))
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(
                localScanner: localScanner,
                searchService: searchService,
                historyRepository: historyRepository,
                playlistRepository: playlistRepository,
                songRepository: songRepository,
                audioCacheManager: audioCacheManager,
                syncService: syncService,
                networkMonitor: networkMonitor,
                player: player
            )
            .task {
                try? await database.prepare()
                await cacheCleanupService.startPeriodicCleanup()
                if syncService.isConfigured {
                    await syncService.syncNow { songs, playlistId in
                        for song in songs {
                            await player.cacheSongForOfflinePlaylist(song, playlistId: playlistId)
                        }
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                player.handleEnterBackground()
            }
        }
    }
}
