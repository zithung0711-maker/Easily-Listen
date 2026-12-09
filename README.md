# Easily Listen

App nghe nhạc cá nhân native iOS (SwiftUI + AVFoundation + SQLite3 FTS5), không quảng cáo, tự động cache offline 30 ngày, hỗ trợ Group Offline pin vĩnh viễn và đóng gói `.ipa` trên Linux bằng `ipeddle` (không cần Mac).

## Tech Stack đã verify
- **Ngôn ngữ / UI:** Swift 6+ (`@MainActor`, `Sendable`, `@preconcurrency import AVFoundation`), SwiftUI thuần (iOS 17+, không dùng `#Preview`, không dùng `.xcassets`).
- **Database:** SQLite3 raw C API (WAL mode, FTS5 + 3 trigger đồng bộ, migration `user_version = 1`).
- **Dependencies (`Package.swift`):**
  - `apple/swift-collections` (`1.1.4`, `OrderedCollections`)
  - `b5i/YouTubeKit` (`2.8.0`)
  - `sqlite3` system library
- **Nguồn nhạc:**
  - **Local:** quét `Documents/EasilyListen/Music/` (hiện trực tiếp trong ứng dụng Tệp / Files).
  - **YouTube:** search + extract audio-only qua `YouTubeKit`, pre-buffer toàn bộ file trước khi phát.
  - **SoundCloud:** tự extract public `client_id` runtime (3 fallback regex/`__sc_hydration`, cache `UserDefaults`, retry 401 đúng 1 lần, backoff 60s khi 429), hỗ trợ tải HLS `.m3u8` qua `AVAssetDownloadURLSession`, bài `SNIP` (Go+ only) tự fallback qua YouTube.
  - **Spotify (metadata-only):** Spotify Web API lấy metadata, tự resolve âm thanh qua YouTube/SoundCloud.

---

## 1. Lấy file `.ipa` từ GitHub Actions (Nhanh nhất)

Mỗi lần push lên `main`, workflow [.github/workflows/build.yml](.github/workflows/build.yml) chạy 2 job:
1. `macos-verify`: compile kiểm chứng trên `xcodebuild` (iOS Simulator).
2. `ubuntu-ipeddle`: build `.ipa` unsigned trên `ubuntu-24.04` bằng `ipeddle`.

Cách tải `.ipa`:
1. Vào tab **Actions** trên GitHub repo → chọn run mới nhất đã xanh cả 2 job.
2. Cuộn xuống mục **Artifacts** → tải **`EasilyListen-ipa`**.
3. Giải nén ra file `EasilyListen.ipa`.

---

## 2. Tự build `.ipa` trên Linux / WSL2 Ubuntu 24.04

Nếu muốn build trực tiếp trên máy Linux hoặc Windows WSL2 Ubuntu:

### Bước 1: Cài thư viện hệ thống & `ipeddle`
```bash
sudo apt-get update
sudo apt-get install -y binutils git libc6-dev libcurl4-openssl-dev libedit2 \
  libgcc-13-dev libstdc++-13-dev libxml2-dev libncurses-dev libz3-dev \
  pkg-config tzdata unzip zlib1g-dev libtool-bin python3-pip pipx

pipx install 'ipeddle[icons]'
export PATH="$HOME/.local/bin:$PATH"
```

### Bước 2: Setup toolchain + iOS SDK (chỉ làm 1 lần, cần ~4 GB trống)
```bash
ipeddle setup
ipeddle doctor
```

### Bước 3: Build & kiểm tra `.ipa`
```bash
git clone https://github.com/zithung0711-maker/Easily-Listen.git
cd Easily-Listen
IPEDDLE_VERBOSE=1 ipeddle build . --inspect
```
File đầu ra nằm tại `.build/EasilyListen.ipa`.

---

## 3. Cài đặt lên iPhone (Windows / không cần Mac)

### Cách A: Sideloadly (khuyên dùng trên Windows)
1. Cài **iTunes** (bản tải trực tiếp từ Apple, không phải Microsoft Store) và **Sideloadly** (`sideloadly.io`).
2. Cắm iPhone vào PC qua cáp USB, mở khoá iPhone và bấm **Tin cậy (Trust)** máy tính.
3. Mở Sideloadly → kéo file `EasilyListen.ipa` vào ô **IPA**.
4. Nhập Apple ID (tài khoản miễn phí dùng được), bấm **Start**.
5. Sau khi cài xong, trên iPhone thực hiện:
   - **Cài đặt → Cài đặt chung → VPN & Quản lý thiết bị** → chọn Apple ID của bạn → **Tin cậy**.
   - **Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển (Developer Mode)** → Bật (yêu cầu khởi động lại iPhone lần đầu).

### Cách B: AltStore (tự gia hạn qua Wi-Fi)
1. Cài AltServer trên Windows, cài AltStore lên iPhone.
2. Mở AltStore trên iPhone → tab **My Apps** → bấm **+** → chọn `EasilyListen.ipa`.

### Lưu ý gia hạn 7 ngày (Apple ID miễn phí)
- App ký bằng Apple ID miễn phí có hạn **7 ngày**.
- Với Sideloadly: bật tùy chọn **Automatic App Refresh** (qua Wi-Fi cùng mạng PC) hoặc cắm cáp bấm Start lại để gia hạn mà không mất dữ liệu nhạc/SQLite/cache đã tải.

---

## 4. Nạp nhạc Local & cấu hình Spotify sau khi cài

### Nhạc Local
1. Mở ứng dụng **Tệp (Files)** trên iPhone → **Trên iPhone của tôi** → **Easily Listen** → **Music**.
2. Chép các file `.mp3`, `.m4a`, `.aac`, `.wav`, `.flac` vào thư mục này.
3. Mở app Easily Listen → tab **Thư viện** → bấm nút làm mới (`↻`).

### Spotify Search (tuỳ chọn, chỉ metadata)
1. Copy `Config.example.plist` thành `Config.plist` trên máy tính (không commit lên git).
2. Điền đủ `SPOTIFY_CLIENT_ID` và `SPOTIFY_CLIENT_SECRET` từ `developer.spotify.com`.
3. Chép `Config.plist` vào **Tệp → Trên iPhone của tôi → Easily Listen → Config.plist**.

---

## 5. Checklist nghiệm thu toàn dự án (M1 – M5)

- [ ] App bundle `.ipa` ≤ 20 MB (kiểm tra kích thước artifact `EasilyListen-ipa` và dung lượng app trên iPhone).
- [ ] Khởi động app < 1 giây trên iPhone 13 Pro Max.
- [ ] Phát nhạc nền liên tục 2 giờ, mức tụt pin ≤ 5%.
- [ ] Benchmark FTS5 1000 bài < 100ms (Tab **Thư viện** → icon đồng hồ góc trái trên → **Chạy benchmark 1000 bài**).
- [ ] Search đa nguồn (Local + YouTube + SoundCloud) trả kết quả < 3 giây.
- [ ] Tap bài streaming lần đầu từ bấm đến có tiếng < 5 giây; lần 2 (đã cache) < 500ms.
- [ ] Cache cleanup 30 ngày: bài quá 30 ngày không pin bị xoá, bài trong Group Offline giữ nguyên.
- [ ] Group Offline: bật `Offline` hoặc thêm bài vào group → tự tải nền; xoá khỏi group → quay lại rule 30 ngày.
- [ ] Mất mạng giữa bài: bài đang phát chạy hết từ cache (cả YouTube progressive lẫn SoundCloud HLS); bài tiếp chưa cache → dừng và hiện toast `"Mất kết nối, không thể phát bài tiếp"`.
- [ ] Lock Screen & Bluetooth: hiển thị tiêu đề/nghệ sĩ/tiến độ và điều khiển Play/Pause/Next/Prev/Tua được.
- [ ] Build `.ipa` thành công trên Linux qua `ipeddle` (`ubuntu-ipeddle` xanh).
- [ ] Cài đặt và mở thành công trên iPhone 13 Pro Max (iOS 27.0) qua Sideloadly.

---

## 6. Chạy bản Web + App Desktop Windows (PWA) & Đồng bộ giữa các thiết bị

### Bước 1: Chạy Web trên laptop (1 click)
1. Double-click [start-easily-listen.bat](start-easily-listen.bat) (cần sẵn Python 3.10+ và Node.js 18+).
2. Lần đầu chạy script tự tạo `server/.venv`, cài `yt-dlp` / FastAPI, build `web/dist` và tự mở `http://127.0.0.1:8787`.

### Bước 2: Cài thành App Windows (PWA)
1. Mở `http://127.0.0.1:8787` bằng **Microsoft Edge**, **Brave** hoặc **Chrome**.
2. Bấm icon **Cài đặt ứng dụng (Install Easily Listen)** ở cuối thanh địa chỉ → app mở thành cửa sổ riêng như phần mềm Windows và có shortcut trên Desktop/Start Menu.
3. Chép nhạc local laptop vào `server/data/music/` rồi bấm **Quét nhạc local**.

### Bước 3: Bật đồng bộ Playlist giữa laptop và nhiều iPhone
- **Trên Web / Desktop PWA:** bấm **Đồng bộ Cloud** ở thanh trái → nhập URL `https://easily-listen-sync.easilylisten-personal.workers.dev` + `SYNC_TOKEN` → **Lưu & Đồng bộ ngay**.
- **Trên mỗi iPhone:** tab **Playlist → icon đồng bộ góc trái trên** → nhập đúng URL + `SYNC_TOKEN` → **Đồng bộ ngay**.
- Từ đó tạo/sửa/xoá playlist ở bất kỳ máy nào đều đồng bộ 2 chiều; bài nhạc trong playlist `Offline` tự động được tải cache về từng máy.

### Bước 4: Mở app không cần bật cửa sổ terminal (`EasilyListen.vbs`)
- Double-click [EasilyListen.vbs](EasilyListen.vbs) để tự chạy server ngầm (`start-easily-listen-bg.bat`) và mở app dạng cửa sổ riêng (Brave/Edge `--app`).
- Khi muốn dừng server chạy ngầm: chạy [stop-easily-listen.bat](stop-easily-listen.bat).
- **Tự khởi động server khi đăng nhập Windows (Task Scheduler):**
  1. Mở **Task Scheduler** → **Create Basic Task...** → đặt tên `Easily Listen Server`.
  2. Trigger: **When I log on**.
  3. Action: **Start a program** → chọn `wscript.exe`, **Add arguments**: `"C:\Users\ASUS\.gemini\antigravity\scratch\EasilyListen\start-easily-listen-bg.bat"` (hoặc chạy qua `cmd.exe /c start "" /min "C:\...\start-easily-listen-bg.bat"`).
  4. Lưu lại → từ sau chỉ cần bấm icon PWA ngoài Desktop/Start Menu để mở ngay.

---

## 7. Checklist đo lường RAM / Pin / Startup / FPS

- [ ] **Đo RAM:** Mở Task Manager → kiểm tra tiến trình `python.exe` (uvicorn) và `brave.exe` / `msedgewebview2.exe` trước và sau tối ưu (mục tiêu Python < 120 MB khi mới mở, tab Web < 150 MB).
- [ ] **Đo Pin:** Windows **Settings → System → Power & battery** → xem mục **Battery usage** sau 1 giờ nghe nhạc liên tục (khi ẩn tab hoặc pin < 20%, animation tự tắt).
- [ ] **Đo Startup:** Từ lúc double-click `EasilyListen.vbs` (hoặc icon PWA khi server đã chạy) đến khi bấm phát nhạc < 3 giây.
- [ ] **Đo FPS:** Chrome/Brave DevTools (`F12`) → **Performance** → record 10 giây cuộn danh sách bài → FPS > 50 (mượt ~60fps).

---

## 8. Cập nhật app iOS qua Wi-Fi bằng SideStore (không cần cáp)

Mỗi khi push code lên nhánh `main`, GitHub Actions (`ubuntu-ipeddle`) tự động build `.ipa` kèm file `source.json` và đẩy lên GitHub Release `latest`:

1. Cài **SideStore** lên iPhone (chỉ cần máy tính 1 lần lúc đầu để cài SideStore và tạo pairing file).
2. Mở SideStore → tab **Sources** → bấm **+** → dán link:
   ```text
   https://github.com/zithung0711-maker/Easily-Listen/releases/download/latest/source.json
   ```
3. Cài **Easily Listen** từ Source vừa thêm.
4. Về sau mỗi lần push code mới lên GitHub, chỉ cần mở SideStore trên iPhone bấm **Update** để kéo bản mới qua Wi-Fi (và dùng **Shortcuts → Refresh All** hằng ngày để tự gia hạn 7 ngày).

> **Lưu ý nếu repo để Private:** SideStore trên iPhone không tải trực tiếp được link `source.json` từ repo Private. Nếu giữ repo Private, anh mở app GitHub trên iPhone tải artifact `EasilyListen-ipa` rồi chọn **Share → SideStore** để cài đè; còn muốn bấm **Update** 1 chạm trong SideStore thì cần bật repo (hoặc 1 repo release riêng) sang Public (`.env` và `Config.plist` đã được `.gitignore` chặn nên không bị lộ).
