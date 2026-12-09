import SwiftUI

struct LibraryView: View {
    let localScanner: LocalFileScanner
    let playlistRepository: PlaylistRepository
    let songRepository: SongRepository
    let audioCacheManager: AudioCacheManager
    @ObservedObject var syncService: PlaylistSyncService
    @ObservedObject var player: AudioPlayerManager

    @State private var songs: [UnifiedSong] = []
    @State private var isScanning = false
    @State private var errorText: String?
    @State private var songForPlaylist: UnifiedSong?
    @State private var isDiagnosticsPresented = false

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()

            Group {
                if isScanning && songs.isEmpty {
                    ProgressView("Đang quét nhạc local...")
                        .tint(AppTheme.accent)
                } else if songs.isEmpty {
                    emptyStateView
                } else {
                    List {
                        ForEach(songs) { song in
                            SongRowButton(song: song, isCurrent: player.currentSong?.id == song.id) {
                                Haptics.light()
                                player.play(song: song, in: songs)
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
        }
        .navigationTitle("Thư viện")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    isDiagnosticsPresented = true
                } label: {
                    Image(systemName: "speedometer")
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.light()
                    Task { await rescan() }
                } label: {
                    if isScanning {
                        ProgressView()
                            .tint(AppTheme.accent)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isScanning)
            }
        }
        .sheet(item: $songForPlaylist) { song in
            AddToPlaylistSheet(
                song: song,
                playlistRepository: playlistRepository,
                songRepository: songRepository,
                syncService: syncService,
                player: player
            )
        }
        .sheet(isPresented: $isDiagnosticsPresented) {
            DiagnosticsSheet(audioCacheManager: audioCacheManager)
        }
        .task {
            await loadInitialAndScan()
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 44))
                .foregroundStyle(AppTheme.accent)

            Text("Chưa có nhạc trong máy")
                .font(.headline)
                .foregroundStyle(AppTheme.textPrimary)

            Text("Mở ứng dụng Tệp (Files) → Trên iPhone của tôi → Easily Listen → Music và chép file .mp3, .m4a, .flac vào đó rồi bấm Quét lại.")
                .font(.subheadline)
                .foregroundStyle(AppTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(AppTheme.danger)
            }

            Button {
                Haptics.light()
                Task { await rescan() }
            } label: {
                Text("Quét lại thư mục")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(AppTheme.accent, in: Capsule())
                    .foregroundStyle(AppTheme.background)
            }
            .padding(.top, 4)
        }
        .padding()
    }

    private func loadInitialAndScan() async {
        if let cached = try? await localScanner.loadCachedLocalSongs(), !cached.isEmpty {
            songs = cached
        }
        await rescan()
    }

    private func rescan() async {
        isScanning = true
        errorText = nil
        do {
            songs = try await localScanner.scan()
        } catch {
            errorText = error.localizedDescription
        }
        isScanning = false
    }
}

private struct DiagnosticsSheet: View {
    let audioCacheManager: AudioCacheManager
    @Environment(\.dismiss) private var dismiss

    @State private var isRunningBench = false
    @State private var benchResult: FTSBenchmarkResult?
    @State private var benchError: String?
    @State private var cleanupMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AppTheme.background.ignoresSafeArea()

                List {
                    Section("Benchmark FTS5 (1000 bài)") {
                        Button {
                            Task {
                                isRunningBench = true
                                benchError = nil
                                do {
                                    benchResult = try await FTSBenchmark.run1000Songs()
                                } catch {
                                    benchError = error.localizedDescription
                                }
                                isRunningBench = false
                            }
                        } label: {
                            HStack {
                                Text(isRunningBench ? "Đang chạy benchmark..." : "Chạy benchmark 1000 bài")
                                    .foregroundStyle(AppTheme.accent)
                                Spacer()
                                if isRunningBench {
                                    ProgressView().tint(AppTheme.accent)
                                }
                            }
                        }
                        .disabled(isRunningBench)
                        .listRowBackground(AppTheme.surface)

                        if let benchResult {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Insert \(benchResult.songCount) bài: \(String(format: "%.1f", benchResult.insertDurationMs)) ms")
                                Text("Search TB: \(String(format: "%.2f", benchResult.averageQueryMs)) ms | Max: \(String(format: "%.2f", benchResult.maxQueryMs)) ms")
                                    .foregroundStyle(benchResult.maxQueryMs < 100 ? AppTheme.accent : AppTheme.danger)
                                Text("Tổng kết quả khớp (10 truy vấn): \(benchResult.sampleHitCount)")
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            .font(.caption.monospacedDigit())
                            .listRowBackground(AppTheme.surface)
                        }

                        if let benchError {
                            Text(benchError)
                                .font(.caption)
                                .foregroundStyle(AppTheme.danger)
                                .listRowBackground(AppTheme.surface)
                        }
                    }

                    Section("Cache Offline") {
                        Button {
                            Task {
                                let removed = await audioCacheManager.cleanupExpired(olderThanDays: 30)
                                cleanupMessage = "Đã xoá \(removed) bài cache quá 30 ngày (giữ nguyên bài pin)."
                            }
                        } label: {
                            Text("Dọn cache quá 30 ngày ngay")
                                .foregroundStyle(AppTheme.accent)
                        }
                        .listRowBackground(AppTheme.surface)

                        if let cleanupMessage {
                            Text(cleanupMessage)
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                                .listRowBackground(AppTheme.surface)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Kiểm tra hiệu năng")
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

struct SongRowButton: View {
    let song: UnifiedSong
    let isCurrent: Bool
    var isDownloading: Bool = false
    var downloadProgress: Double = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if isDownloading {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(AppTheme.surfaceElevated)
                            .frame(width: 44, height: 44)
                        ProgressView()
                            .tint(AppTheme.accent)
                    }
                } else {
                    CachedThumbnailView(
                        url: song.thumbnailURL,
                        size: 44,
                        cornerRadius: 8,
                        isCurrent: isCurrent
                    )
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(.body.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? AppTheme.accent : AppTheme.textPrimary)
                        .lineLimit(1)

                    Text(song.artist)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .lineLimit(1)

                    if isDownloading {
                        ProgressView(value: downloadProgress)
                            .tint(AppTheme.accent)
                    } else if let note = song.sourceNote {
                        Text(note)
                            .font(.caption2)
                            .foregroundStyle(AppTheme.accent)
                            .lineLimit(1)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text(song.source.displayName)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeBackground, in: Capsule())
                        .foregroundStyle(badgeForeground)

                    if song.duration > 0 {
                        Text(AppTheme.formatDuration(song.duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var badgeBackground: Color {
        switch song.source {
        case .youtube:
            return AppTheme.danger.opacity(0.20)
        case .soundcloud:
            return Color(red: 1.0, green: 0.42, blue: 0.12).opacity(0.20)
        case .spotify:
            return Color(red: 0.12, green: 0.84, blue: 0.38).opacity(0.20)
        default:
            return AppTheme.surfaceElevated
        }
    }

    private var badgeForeground: Color {
        switch song.source {
        case .youtube:
            return AppTheme.danger
        case .soundcloud:
            return Color(red: 1.0, green: 0.54, blue: 0.24)
        case .spotify:
            return Color(red: 0.18, green: 0.88, blue: 0.45)
        default:
            return AppTheme.textSecondary
        }
    }
}
