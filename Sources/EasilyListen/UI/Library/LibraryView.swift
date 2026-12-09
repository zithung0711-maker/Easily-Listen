import SwiftUI

struct LibraryView: View {
    let localScanner: LocalFileScanner
    @ObservedObject var player: AudioPlayerManager

    @State private var songs: [UnifiedSong] = []
    @State private var isScanning = false
    @State private var errorText: String?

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
                                player.play(song: song, in: songs)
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
            ToolbarItem(placement: .topBarTrailing) {
                Button {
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

struct SongRowButton: View {
    let song: UnifiedSong
    let isCurrent: Bool
    var isDownloading: Bool = false
    var downloadProgress: Double = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isCurrent ? AppTheme.accent.opacity(0.2) : AppTheme.surfaceElevated)
                        .frame(width: 44, height: 44)
                    if isDownloading {
                        ProgressView()
                            .tint(AppTheme.accent)
                    } else {
                        Image(systemName: isCurrent ? "waveform" : "music.note")
                            .foregroundStyle(isCurrent ? AppTheme.accent : AppTheme.textSecondary)
                    }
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
