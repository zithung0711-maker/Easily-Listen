# Lộ trình phát triển Easily Listen

Tài liệu theo dõi kế hoạch 5 milestone cho ứng dụng iOS cá nhân **Easily Listen**.

## Ràng buộc kỹ thuật đã chốt
- Ngôn ngữ: Swift 6+ (`@MainActor`, `@preconcurrency import AVFoundation`), strict concurrency.
- Deployment target: `.iOS(.v17)` (iPhone 13 Pro Max, iOS 27.0).
- UI: SwiftUI thuần, màu định nghĩa trong code (`Color(red:green:blue:)`), app icon PNG thuần (`icon = "Icon.png"` trong `ipeddle.toml`), không dùng `.xcassets`, không dùng macro `#Preview` (không được `ipeddle` hỗ trợ).
- Database: SQLite3 raw C API (FTS5 + WAL).
- Nguồn nhạc: Local + YouTube (`b5i/YouTubeKit`) + SoundCloud (API v2 + public web `client_id`) + Spotify (metadata-only qua Spotify Web API, resolve audio qua YouTube/SoundCloud). Bỏ qua Apple Music / MusicKit.
- `Info.plist`: bật `UIBackgroundModes` gồm `audio` và `fetch` ngay từ M1 để hỗ trợ `AVAssetDownloadURLSession` chạy nền ở M3.

---

## Milestone 1 — Nền tảng + Local + Audio + CI baseline
- `Package.swift` (`.iOS(.v17)`, `swift-collections`, `sqlite3`), `ipeddle.toml` (`icon = "Icon.png"`), `Icon.png` thuần, `Info.plist` (`audio` + `fetch`), `.github/workflows/build.yml`.
- `Database.swift` (SQLite3 raw, migration v1, FTS5 + 3 trigger, WAL).
- `SongRepository`, `HistoryRepository`, `PlaylistRepository`, `CacheRepository`.
- `LocalFileScanner` (`Documents/EasilyListen/Music/`), `AudioPlayerManager`, `NowPlayingManager`.
- `LocalSearchProvider` + `UnifiedSearchService` (Local).
- UI cơ bản: `RootTabView`, `LibraryView`, `SearchView`, `PlayerView`, `HistoryView`.
- Checkpoint: CI `macos-verify` và `ubuntu-ipeddle` pass trước khi sang M2.

---

## Milestone 2 — YouTube + Cache offline cơ bản
- Tích hợp `YouTubeKit` (`b5i/YouTubeKit`) qua SPM.
- `YouTubeSearchProvider` (search + cache `search_cache` TTL 7 ngày + lưu `stream_expires_at` + re-extract khi hết hạn).
- `AudioCacheManager.downloadStreaming(song)` tải full file vào `Caches/EasilyListen/Audio/` (`isExcludedFromBackup = true`) trước khi phát.
- `AudioPlayerManager` kiểm tra cache trước khi phát; hiển thị progress tải nhỏ trên UI.
- Checkpoint: test 3 bài YouTube, kiểm tra mất mạng giữa bài vẫn phát hết từ cache.

---

## Milestone 3 — Đa nguồn + HLS Cache + Offline 30 ngày + Group offline (Đã cập nhật)

### 1. SoundCloudSearchProvider (Không cần SoundCloud Developer App)
- **Tự extract `client_id` runtime:**
  - Tải trang `https://soundcloud.com` và JS bundle từ `a-v2.sndcdn.com`.
  - Áp dụng 3 fallback pattern theo thứ tự:
    1. `client_id["' ]?\s*[:=]\s*["']([a-zA-Z0-9]{32})["']`
    2. `apiClient\.id\s*=\s*["']([a-zA-Z0-9]{32})["']`
    3. Parse JSON từ `window.__sc_hydration` (regex `__sc_hydration\s*=\s*(\[.*?\]);`)
  - Nếu cả 3 fail → throw lỗi thân thiện `"Không thể kết nối SoundCloud"`, không crash.
  - Cache `client_id` vào `UserDefaults` (key: `soundcloud_client_id`).
  - Không commit/hardcode bất kỳ `client_id` nào vào source code production.
- **Xử lý rotate `client_id` (HTTP 401):**
  - Khi API trả `401 Unauthorized` → xoá/refresh `client_id` mới và retry request **đúng 1 lần**.
  - Nếu vẫn 401 → throw lỗi rõ ràng cho UI, không lặp vô hạn.
- **Xử lý `SNIP` policy (Go+ only):**
  - Kiểm tra `track.policy`:
    - `"ALLOW"` → lấy transcoding HLS/progressive bình thường.
    - `"SNIP"` → không phát preview 30 giây; tự fallback sang YouTube qua `resolveViaOtherSource(title:artist:preferredSource: .youtube)` và gắn `sourceNote = "Phát qua YouTube (bài gốc SoundCloud Go+)"`.
- **Rate limit (HTTP 429):**
  - Gặp 429 → backoff **60 giây**, hiển thị toast `"Vui lòng đợi 1 phút"`, **không** tự retry ngay.
  - Giảm tải request bằng `search_cache` (TTL 7 ngày), `audio_cache`, và debounce search ≥ 350ms.

### 2. SpotifySearchProvider (Metadata-only)
- Dùng Spotify Web API (Client ID/Secret lưu trong `Config.plist`, không commit).
- Chỉ lấy metadata; khi user bấm phát, gọi `UnifiedSearchService.resolveViaOtherSource(title:artist:)` để lấy stream từ YouTube/SoundCloud và gắn `resolvedVia` / `sourceNote`.

### 3. AudioCacheManager & HLSAssetDownloader (Hỗ trợ Progressive + HLS)
- Thiết kế `AudioSource`:
  ```swift
  enum AudioSource {
      case progressive(URL)   // MP3/M4A trực tiếp (YouTube m4a, đôi khi SoundCloud)
      case hls(URL)           // HLS playlist .m3u8 (SoundCloud chủ yếu)
      case localFile(URL)     // Local file (copy vào cache)
  }
  ```
- Điều phối trong `downloadAndCache(song:)`:
  - `.localFile(let url)` → `copyToCache(url, songId: song.id)`.
  - `.streaming(let url, _, _, let sourceType)`:
    - Nếu là HLS (SoundCloud transcoding `protocol == "hls"` hoặc URL `.m3u8` / có `pathExtension == "m3u8"`) → gọi `downloadHLS(url, songId: song.id)`.
    - Ngược lại → gọi `downloadProgressive(url, songId: song.id)`.
- **`downloadProgressive`:** dùng `URLSession.download(from:)` như thiết kế cũ.
- **`downloadHLS` (qua `HLSAssetDownloader`):**
  - Dùng `AVAssetDownloadURLSession` với `URLSessionConfiguration.background(withIdentifier: "hls-download")`.
  - Tạo `AVAssetDownloadTask` cho `AVURLAsset(url: hlsURL)`.
  - Delegate `urlSession(_:assetDownloadTask:didFinishDownloadingTo:)` lưu local `.movpkg` URL vào `audio_cache` (kèm `isExcludedFromBackup = true` và cleanup đệ quy thư mục `.movpkg` khi hết hạn 30 ngày).
- **Phát lại HLS đã cache trong `AudioPlayerManager`:**
  - Dùng `AVPlayerItem(asset: AVURLAsset(url: localURL))` để phát offline.
- **Yêu cầu `Info.plist` (áp dụng từ M1):**
  - `UIBackgroundModes` phải có cả `audio` và `fetch` để `AVAssetDownloadURLSession` tiếp tục tải khi app vào nền.

### 4. Offline 30 ngày + Group Offline + NetworkMonitor + HistoryView
- `AudioCacheManager.cleanupExpired()`: xoá bản ghi & file vật lý (cả file progressive và `.movpkg` HLS) có `last_played_at < now - 30 ngày` và không bị pin.
- `CacheCleanupService`: chạy khi mở app và định kỳ mỗi 6 giờ.
- `Playlist.isOfflinePinned` + toggle `"Offline"` trên UI: gán `pinned_by_playlist_id`, tự tải nền bài chưa cache; bỏ pin quay lại rule 30 ngày.
- `NetworkMonitor` (`NWPathMonitor`) + banner mất mạng nhỏ không chặn UI; dừng và hiện toast khi hết bài hiện tại mà bài tiếp chưa cache.
- `HistoryView` đầy đủ 3 mục: Tiếp tục nghe / Nghe gần đây / Nghe nhiều nhất.

### 5. Danh sách file thay đổi / thêm mới cho M3 (so với kế hoạch M3 ban đầu)
- `Search/SoundCloudSearchProvider.swift` (THÊM MỚI) — extract `client_id` (3 fallback + cache `UserDefaults` + retry 401 đúng 1 lần), kiểm tra `policy` (`ALLOW`/`SNIP`), xử lý 429 backoff 60s.
- `Search/SpotifySearchProvider.swift` (THÊM MỚI, từ kế hoạch M3 ban đầu) — metadata-only qua `Config.plist`.
- `Search/UnifiedSong.swift` (SỬA) — thêm `sourceNote: String?`.
- `Search/UnifiedSearchService.swift` (SỬA) — hỗ trợ `resolveViaOtherSource(title:artist:preferredSource:)` dùng chung cho cả Spotify và SoundCloud `SNIP`.
- `Cache/AudioCacheManager.swift` (SỬA) — thêm enum `AudioSource`, phân nhánh `downloadProgressive` và `downloadHLS`, xử lý xoá `.movpkg` khi cleanup.
- `Cache/HLSAssetDownloader.swift` (THÊM MỚI) — wrapper `AVAssetDownloadURLSession` + delegate `didFinishDownloadingTo`.
- `Audio/AudioPlayerManager.swift` (SỬA) — phát `AVPlayerItem(asset: AVURLAsset(url: localURL))` cho HLS cache.
- `Info.plist` (SỬA — áp dụng sớm từ M1) — thêm `fetch` vào `UIBackgroundModes`.
- `UI/Search/SearchView.swift` (SỬA) — hiển thị `sourceNote` dưới tên nghệ sĩ nếu có.
- `UI/Search/SearchErrorToast.swift` (THÊM MỚI) — toast thông báo lỗi 429 (`"Vui lòng đợi 1 phút"`) và 401/lỗi kết nối.

### 6. Checklist test M3
- [ ] Search SoundCloud trả kết quả (dùng public `client_id`, không cần đăng ký app).
- [ ] Xoá `UserDefaults` key `soundcloud_client_id` → app tự extract lại, search vẫn hoạt động.
- [ ] Giả lập 401 (sửa `client_id` thành invalid) → app tự fetch lại, retry đúng 1 lần, thành công; nếu vẫn 401 → báo lỗi rõ ràng, không loop.
- [ ] Bài `SNIP` (Go+ only) → app tự fallback YouTube, hiển thị `sourceNote` `"Phát qua YouTube (bài gốc SoundCloud Go+)"`.
- [ ] Bài `ALLOW` → phát bình thường từ HLS.
- [ ] Download HLS hoàn tất → phát lại offline được (tắt mạng).
- [ ] Mất mạng giữa bài HLS đã cache → vẫn phát hết.
- [ ] Mất mạng khi đang tải HLS lần đầu → toast lỗi, không crash.
- [ ] Gặp 429 → toast `"Vui lòng đợi 1 phút"`, backoff 60s, không tự retry ngay.
- [ ] Tắt app trong khi HLS đang tải → mở lại thấy progress tiếp tục nhờ `UIBackgroundModes` có `fetch`.
- [ ] Cleanup 30 ngày: giả lập `last_played_at < now - 30 ngày` → xoá cả progressive lẫn `.movpkg` HLS nếu không pin; bài pin giữ nguyên.
- [ ] Group offline: thêm bài vào playlist `is_offline_pinned = 1` → tự download; xoá khỏi group → quay lại rule 30 ngày.
- [ ] `NetworkMonitor` banner + `HistoryView` 3 mục hiển thị đúng.

---

## Milestone 4 — Playlist + Polish (Đã pass CI)
- Playlist CRUD, đổi tên, kéo thả (`EditButton` + `.onMove`), context menu `"Phát tiếp theo"`, `"Thêm vào hàng đợi"`, `"Thêm vào playlist..."`.
- Player: shuffle, repeat (`off`/`all`/`one`), queue sheet, `ThumbnailCache` (≤ 128×128), `Haptics`, dark mode.
- Benchmark FTS5 với 1000 bài (`FTSBenchmark.run1000Songs()`, truy cập từ nút đồng hồ trong `Thư viện`).

## Milestone 5 — Build IPA + Cài đặt
- Đã ghi đầy đủ hướng dẫn build `.ipa` qua GitHub Actions / Linux (`ipeddle`) và cài lên iPhone bằng Sideloadly / AltStore trong `README.md`.
- Tương thích `ipeddle` đã verify trên CI:
  - Dùng `ObservableObject` + `@Published` thay vì macro `@Observable` (tránh lỗi `shouldNotifyObservers` với stub SDK 18.6).
  - Dùng `SHA256Util` pure-Swift thay `CryptoKit` (tránh thiếu symbol link trên stub SDK 18.6).
  - Pin `apple/swift-collections` ở `1.1.4`, `b5i/YouTubeKit` ở `2.8.0`, và giữ `swiftc-flags = ["-Xlinker", "-U", "-Xlinker", "_swift_coroFrameAlloc"]` trong `ipeddle.toml`.
