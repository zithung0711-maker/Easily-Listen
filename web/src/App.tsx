import { ReactNode, useEffect, useRef, useState } from "react";
import { api } from "./api";
import { AcousticStage } from "./components/AcousticStage";
import {
  IconArrowDown,
  IconArrowLeft,
  IconArrowUp,
  IconClose,
  IconCloud,
  IconFolderPlus,
  IconHistory,
  IconLibrary,
  IconMusic,
  IconNext,
  IconOffline,
  IconPause,
  IconPlay,
  IconPlaylist,
  IconPlayNext,
  IconPlus,
  IconPrev,
  IconRefresh,
  IconRepeat,
  IconRepeatOne,
  IconQueue,
  IconSearch,
  IconShuffle,
  IconTrash,
  IconWifiOff,
} from "./Icons";
import { HistoryResponse, Playlist, Song, SourceType, SyncConfig } from "./types";

type Tab = "library" | "search" | "playlists" | "history";
type RepeatMode = "off" | "all" | "one";

function formatTime(sec: number): string {
  if (!Number.isFinite(sec) || sec <= 0) return "0:00";
  const total = Math.floor(sec);
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, "0")}`;
}

export default function App() {
  const [tab, setTab] = useState<Tab>("library");
  const [isOnline, setIsOnline] = useState<boolean>(navigator.onLine);
  const [toast, setToast] = useState<string | null>(null);

  // Library
  const [librarySongs, setLibrarySongs] = useState<Song[]>([]);
  const [isScanning, setIsScanning] = useState(false);

  // Search
  const [query, setQuery] = useState("");
  const [sourceFilter, setSourceFilter] = useState<SourceType | undefined>(undefined);
  const [searchResults, setSearchResults] = useState<Song[]>([]);
  const [isSearching, setIsSearching] = useState(false);

  // Playlists
  const [playlists, setPlaylists] = useState<Playlist[]>([]);
  const [selectedPlaylist, setSelectedPlaylist] = useState<Playlist | null>(null);
  const [playlistSongs, setPlaylistSongs] = useState<Song[]>([]);
  const [newPlaylistName, setNewPlaylistName] = useState("");
  const [newPlaylistOffline, setNewPlaylistOffline] = useState(false);
  const [songForPlaylist, setSongForPlaylist] = useState<Song | null>(null);

  // History
  const [history, setHistory] = useState<HistoryResponse>({
    continue_listening: [],
    recent: [],
    most_played: [],
  });

  // Sync modal
  const [isSyncOpen, setIsSyncOpen] = useState(false);
  const [syncConfig, setSyncConfig] = useState<SyncConfig>({
    sync_url: "",
    has_token: false,
    last_synced_at: null,
  });
  const [syncUrlInput, setSyncUrlInput] = useState("");
  const [syncTokenInput, setSyncTokenInput] = useState("");
  const [isSyncing, setIsSyncing] = useState(false);

  // Queue & Audio Player
  const mainRef = useRef<HTMLElement | null>(null);
  const audioRef = useRef<HTMLAudioElement | null>(null);
  const [queue, setQueue] = useState<Song[]>([]);
  const [originalQueue, setOriginalQueue] = useState<Song[]>([]);
  const [currentIndex, setCurrentIndex] = useState(0);
  const [isPlaying, setIsPlaying] = useState(false);
  const [isPreparing, setIsPreparing] = useState(false);
  const [currentTime, setCurrentTime] = useState(0);
  const [duration, setDuration] = useState(0);
  const [isShuffle, setIsShuffle] = useState(false);
  const [repeatMode, setRepeatMode] = useState<RepeatMode>("off");
  const [isQueueOpen, setIsQueueOpen] = useState(false);

  // History tracking refs (10s threshold + 5s throttle)
  const historySessionIdRef = useRef<number | null>(null);
  const lastHistoryPushRef = useRef<number>(0);

  const currentSong = queue[currentIndex] ?? null;

  const showToast = (msg: string) => {
    setToast(msg);
  };

  useEffect(() => {
    if (!toast) return;
    const t = setTimeout(() => setToast(null), 4000);
    return () => clearTimeout(t);
  }, [toast]);

  useEffect(() => {
    const onOnline = () => setIsOnline(true);
    const onOffline = () => setIsOnline(false);
    window.addEventListener("online", onOnline);
    window.addEventListener("offline", onOffline);
    return () => {
      window.removeEventListener("online", onOnline);
      window.removeEventListener("offline", onOffline);
    };
  }, []);

  // Initial load + auto-sync if configured
  useEffect(() => {
    void loadLibrary();
    void loadPlaylists();
    void loadHistory();
    void api.getSyncConfig().then((cfg) => {
      setSyncConfig(cfg);
      setSyncUrlInput(cfg.sync_url);
      if (cfg.sync_url && cfg.has_token) {
        void runSync(true);
      }
    }).catch(() => {});
  }, []);

  // Debounced search (>= 350ms)
  useEffect(() => {
    const handle = setTimeout(() => {
      if (tab === "search") {
        void executeSearch(query, sourceFilter);
      }
    }, 350);
    return () => clearTimeout(handle);
  }, [query, sourceFilter, tab]);

  async function loadLibrary() {
    try {
      const res = await api.getLibrary();
      setLibrarySongs(res.songs);
    } catch {
      // ignore initial failure
    }
  }

  async function rescanLibrary() {
    setIsScanning(true);
    try {
      const res = await api.scanLibrary();
      setLibrarySongs(res.songs);
    } finally {
      setIsScanning(false);
    }
  }

  async function executeSearch(q: string, source?: SourceType) {
    setIsSearching(true);
    try {
      const res = await api.search(q, source);
      setSearchResults(res.songs);
      if (res.notice) showToast(res.notice);
    } catch (err) {
      showToast(err instanceof Error ? err.message : "Lỗi tìm kiếm");
    } finally {
      setIsSearching(false);
    }
  }

  async function loadPlaylists() {
    try {
      const res = await api.getPlaylists();
      setPlaylists(res.playlists);
    } catch {
      // ignore
    }
  }

  async function openPlaylistDetail(pl: Playlist) {
    setSelectedPlaylist(pl);
    const res = await api.getPlaylistSongs(pl.id);
    setPlaylistSongs(res.songs);
  }

  async function loadHistory() {
    try {
      const res = await api.getHistory();
      setHistory(res);
    } catch {
      // ignore
    }
  }

  async function runSync(silent = false) {
    setIsSyncing(true);
    try {
      const res = await api.syncNow();
      await loadPlaylists();
      if (selectedPlaylist) {
        const updated = (await api.getPlaylists()).playlists.find((p) => p.id === selectedPlaylist.id) ?? null;
        setSelectedPlaylist(updated);
        if (updated) {
          const songsRes = await api.getPlaylistSongs(updated.id);
          setPlaylistSongs(songsRes.songs);
        }
      }
      const cfg = await api.getSyncConfig();
      setSyncConfig(cfg);
      if (!silent) {
        showToast(`Đồng bộ xong (${res.playlists} playlist)`);
      }
    } catch (err) {
      if (!silent) {
        showToast(err instanceof Error ? err.message : "Lỗi đồng bộ");
      }
    } finally {
      setIsSyncing(false);
    }
  }

  // ---- Playback Core ----

  async function playSong(song: Song, newQueue?: Song[], startAt = 0) {
    const base = newQueue && newQueue.length > 0 ? newQueue : [song];
    setOriginalQueue(base);

    let nextQueue = base;
    let nextIdx = Math.max(0, base.findIndex((s) => s.id === song.id));
    if (isShuffle && base.length > 1) {
      const rest = base.filter((s) => s.id !== song.id);
      for (let i = rest.length - 1; i > 0; i--) {
        const j = Math.floor(Math.random() * (i + 1));
        [rest[i], rest[j]] = [rest[j], rest[i]];
      }
      nextQueue = [song, ...rest];
      nextIdx = 0;
    }

    setQueue(nextQueue);
    setCurrentIndex(nextIdx);
    await startQueueIndex(nextQueue, nextIdx, startAt, false);
  }

  async function startQueueIndex(targetQueue: Song[], idx: number, startAt: number, isAutoAdvance: boolean) {
    const song = targetQueue[idx];
    if (!song) return;

    historySessionIdRef.current = null;
    lastHistoryPushRef.current = 0;
    setIsPreparing(true);

    try {
      const prep = await api.prepareSong(song);
      const audio = audioRef.current;
      if (!audio) return;

      audio.src = `${prep.audioUrl}?t=${Date.now()}`;
      audio.currentTime = startAt;
      setDuration(song.duration || 0);
      await audio.play();
      setIsPlaying(true);

      if ("mediaSession" in navigator) {
        navigator.mediaSession.metadata = new MediaMetadata({
          title: song.title,
          artist: song.artist,
          album: song.album ?? "",
          artwork: song.thumbnail_url ? [{ src: song.thumbnail_url, sizes: "300x300", type: "image/jpeg" }] : [],
        });
      }
    } catch (err) {
      setIsPlaying(false);
      if (isAutoAdvance) {
        showToast("Mất kết nối, không thể phát bài tiếp");
      } else {
        showToast(err instanceof Error ? err.message : "Không thể phát bài này");
      }
    } finally {
      setIsPreparing(false);
    }
  }

  function togglePlayPause() {
    const audio = audioRef.current;
    if (!audio || !currentSong) return;
    if (audio.paused) {
      void audio.play();
      setIsPlaying(true);
    } else {
      audio.pause();
      setIsPlaying(false);
      void flushHistory(audio.currentTime, audio.duration || currentSong.duration);
    }
  }

  function nextTrack(isAutoAdvance = false) {
    if (queue.length === 0) return;
    if (currentIndex + 1 < queue.length) {
      const nextIdx = currentIndex + 1;
      setCurrentIndex(nextIdx);
      void startQueueIndex(queue, nextIdx, 0, isAutoAdvance);
    } else if (repeatMode === "all") {
      setCurrentIndex(0);
      void startQueueIndex(queue, 0, 0, isAutoAdvance);
    } else {
      const audio = audioRef.current;
      audio?.pause();
      setIsPlaying(false);
    }
  }

  function prevTrack() {
    if (queue.length === 0) return;
    const audio = audioRef.current;
    if (audio && audio.currentTime > 3) {
      audio.currentTime = 0;
      return;
    }
    const prevIdx = Math.max(0, currentIndex - 1);
    setCurrentIndex(prevIdx);
    void startQueueIndex(queue, prevIdx, 0, false);
  }

  function toggleShuffle() {
    const next = !isShuffle;
    setIsShuffle(next);
    if (!currentSong || queue.length <= 1) return;
    if (next) {
      const rest = queue.filter((s) => s.id !== currentSong.id);
      for (let i = rest.length - 1; i > 0; i--) {
        const j = Math.floor(Math.random() * (i + 1));
        [rest[i], rest[j]] = [rest[j], rest[i]];
      }
      setQueue([currentSong, ...rest]);
      setCurrentIndex(0);
    } else if (originalQueue.length > 0) {
      setQueue(originalQueue);
      setCurrentIndex(Math.max(0, originalQueue.findIndex((s) => s.id === currentSong.id)));
    }
  }

  function cycleRepeat() {
    setRepeatMode((prev) => (prev === "off" ? "all" : prev === "all" ? "one" : "off"));
  }

  function playNext(song: Song) {
    if (!currentSong || queue.length === 0) {
      void playSong(song, [song]);
      return;
    }
    const copy = [...queue];
    copy.splice(currentIndex + 1, 0, song);
    setQueue(copy);
    showToast("Đã thêm vào Phát tiếp theo");
  }

  function appendToQueue(song: Song) {
    if (!currentSong || queue.length === 0) {
      void playSong(song, [song]);
      return;
    }
    setQueue([...queue, song]);
    showToast("Đã thêm vào hàng đợi");
  }

  async function flushHistory(pos: number, dur: number) {
    if (!currentSong) return;
    if (pos <= 10 && historySessionIdRef.current === null) return;
    try {
      const res = await api.reportProgress(currentSong, pos, dur, historySessionIdRef.current);
      if (res.session_id != null) {
        historySessionIdRef.current = res.session_id;
      }
      lastHistoryPushRef.current = Date.now();
    } catch {
      // ignore
    }
  }

  // Media Session handlers for Windows media keys
  useEffect(() => {
    if (!("mediaSession" in navigator)) return;
    navigator.mediaSession.setActionHandler("play", () => togglePlayPause());
    navigator.mediaSession.setActionHandler("pause", () => togglePlayPause());
    navigator.mediaSession.setActionHandler("nexttrack", () => nextTrack(false));
    navigator.mediaSession.setActionHandler("previoustrack", () => prevTrack());
  });

  function renderSongRow(song: Song, list: Song[], extraActions?: ReactNode) {
    const isCur = currentSong?.id === song.id;
    return (
      <div key={song.id} className={`song-row ${isCur ? "current" : ""}`}>
        <div className="song-left" onClick={() => void playSong(song, list)}>
          {song.thumbnail_url ? (
            <img className="thumb" src={song.thumbnail_url} alt="" loading="lazy" decoding="async" />
          ) : (
            <div className="thumb">
              <IconMusic size={16} />
            </div>
          )}
          <div className="song-meta">
            <div className="song-title">{song.title}</div>
            <div className="song-sub">{song.artist}</div>
            {song.source_note && <div className="song-note">{song.source_note}</div>}
          </div>
        </div>
        <div className="song-actions">
          <span className={`badge ${song.source}`}>{song.source}</span>
          {song.duration > 0 && <span className="duration-cell">{formatTime(song.duration)}</span>}
          <button
            className="btn btn-icon"
            title="Phát tiếp theo"
            aria-label="Phát tiếp theo"
            onClick={() => playNext(song)}
          >
            <IconPlayNext size={15} />
          </button>
          <button
            className="btn btn-icon"
            title="Thêm vào hàng đợi"
            aria-label="Thêm vào hàng đợi"
            onClick={() => appendToQueue(song)}
          >
            <IconPlus size={15} />
          </button>
          <button
            className="btn btn-icon"
            title="Thêm vào playlist"
            aria-label="Thêm vào playlist"
            onClick={() => setSongForPlaylist(song)}
          >
            <IconFolderPlus size={15} />
          </button>
          {extraActions}
        </div>
      </div>
    );
  }

  return (
    <div className="app-shell">
      <audio
        ref={audioRef}
        onTimeUpdate={() => {
          const audio = audioRef.current;
          if (!audio || !currentSong) return;
          setCurrentTime(audio.currentTime);
          if (Number.isFinite(audio.duration) && audio.duration > 0) {
            setDuration(audio.duration);
          }
          if (audio.currentTime > 10 && Date.now() - lastHistoryPushRef.current >= 5000) {
            void flushHistory(audio.currentTime, audio.duration || currentSong.duration);
          }
        }}
        onEnded={() => {
          const audio = audioRef.current;
          if (currentSong && audio) {
            const total = audio.duration || currentSong.duration || audio.currentTime;
            void flushHistory(total, total);
          }
          if (repeatMode === "one" && audio) {
            audio.currentTime = 0;
            void audio.play();
            return;
          }
          nextTrack(true);
        }}
      />

      <aside className="sidebar">
        <div className="brand">
          <span className="brand-mark" />
          <span>Easily Listen</span>
        </div>

        <button className={`nav-btn ${tab === "library" ? "active" : ""}`} onClick={() => setTab("library")}>
          <IconLibrary size={17} />
          <span>Thư viện</span>
        </button>
        <button className={`nav-btn ${tab === "search" ? "active" : ""}`} onClick={() => setTab("search")}>
          <IconSearch size={17} />
          <span>Tìm kiếm</span>
        </button>
        <button
          className={`nav-btn ${tab === "playlists" ? "active" : ""}`}
          onClick={() => {
            setTab("playlists");
            void loadPlaylists();
          }}
        >
          <IconPlaylist size={17} />
          <span>Playlist</span>
        </button>
        <button
          className={`nav-btn ${tab === "history" ? "active" : ""}`}
          onClick={() => {
            setTab("history");
            void loadHistory();
          }}
        >
          <IconHistory size={17} />
          <span>Lịch sử</span>
        </button>

        <div className="sidebar-footer">
          <button className="btn btn-accent" onClick={() => setIsSyncOpen(true)}>
            <IconCloud size={15} />
            <span>{isSyncing ? "Đang đồng bộ..." : "Đồng bộ Cloud"}</span>
          </button>
          <button
            className="btn"
            onClick={async () => {
              const res = await api.cleanupCache();
              showToast(`Đã dọn ${res.removed} bài cache quá 30 ngày`);
            }}
          >
            <IconTrash size={15} />
            <span>Dọn cache 30 ngày</span>
          </button>
        </div>
      </aside>

      <main ref={mainRef} className="main-area">
        <div className="main-inner">
          <AcousticStage
            currentSong={currentSong}
            isPlaying={isPlaying}
            isPreparing={isPreparing}
            isOnline={isOnline}
            mainRef={mainRef}
          />

          {!isOnline && (
            <div className="banner-offline">
              <IconWifiOff size={16} />
              <span>Đang ngoại tuyến • Chỉ phát được nhạc Local và bài đã cache trên máy tính</span>
            </div>
          )}

          {toast && (
            <div className="toast" role="status">
              <span>{toast}</span>
              <button className="btn btn-icon" aria-label="Đóng thông báo" onClick={() => setToast(null)}>
                <IconClose size={14} />
              </button>
            </div>
          )}

          {tab === "library" && (
            <>
              <div className="header-row">
                <h1>Thư viện máy tính</h1>
                <button className="btn btn-accent" onClick={() => void rescanLibrary()} disabled={isScanning}>
                  <IconRefresh size={15} />
                  <span>{isScanning ? "Đang quét..." : "Quét nhạc local"}</span>
                </button>
              </div>
              {librarySongs.length === 0 ? (
                <p className="empty-state">
                  Chép file .mp3, .m4a, .flac vào thư mục <code>server/data/music/</code> rồi bấm Quét nhạc local.
                </p>
              ) : (
                <div className="song-list">{librarySongs.map((s) => renderSongRow(s, librarySongs))}</div>
              )}
            </>
          )}

        {tab === "search" && (
          <>
            <div className="header-row">
              <h1>Tìm kiếm đa nguồn</h1>
            </div>
            <input
              className="search-box"
              placeholder="Nhập tên bài hát, nghệ sĩ (Local, YouTube, SoundCloud, Spotify)..."
              value={query}
              onChange={(e) => setQuery(e.target.value)}
            />
            <div className="chips">
              {([
                { label: "Tất cả", value: undefined },
                { label: "Local", value: "local" },
                { label: "YouTube", value: "youtube" },
                { label: "SoundCloud", value: "soundcloud" },
                { label: "Spotify", value: "spotify" },
              ] as const).map((item) => (
                <button
                  key={item.label}
                  className={`chip ${sourceFilter === item.value ? "active" : ""}`}
                  onClick={() => setSourceFilter(item.value)}
                >
                  {item.label}
                </button>
              ))}
            </div>
            {isSearching ? (
              <p className="song-sub">Đang tìm...</p>
            ) : (
              <div className="song-list">{searchResults.map((s) => renderSongRow(s, searchResults))}</div>
            )}
          </>
        )}

        {tab === "playlists" && (
          <>
            {selectedPlaylist ? (
              <>
                <div className="header-row">
                  <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
                    <button className="btn" onClick={() => setSelectedPlaylist(null)}>
                      <IconArrowLeft size={15} />
                      <span>Quay lại</span>
                    </button>
                    <h1>{selectedPlaylist.name}</h1>
                  </div>
                  <button
                    className={`btn ${selectedPlaylist.is_offline_pinned ? "btn-accent" : ""}`}
                    onClick={async () => {
                      const next = !selectedPlaylist.is_offline_pinned;
                      await api.updatePlaylist(selectedPlaylist.id, { is_offline_pinned: next });
                      setSelectedPlaylist({ ...selectedPlaylist, is_offline_pinned: next });
                      await loadPlaylists();
                      showToast(next ? "Đã bật Offline (pin vĩnh viễn)" : "Đã tắt Offline");
                    }}
                  >
                    {selectedPlaylist.is_offline_pinned ? "Offline: BẬT" : "Offline: TẮT"}
                  </button>
                </div>

                <div className="song-list">
                  {playlistSongs.map((s, idx) =>
                    renderSongRow(
                      s,
                      playlistSongs,
                      <>
                        <button
                          className="btn btn-icon"
                          aria-label="Di chuyển lên"
                          disabled={idx === 0}
                          onClick={async () => {
                            const copy = [...playlistSongs];
                            [copy[idx - 1], copy[idx]] = [copy[idx], copy[idx - 1]];
                            setPlaylistSongs(copy);
                            await api.reorderPlaylistSongs(selectedPlaylist.id, copy.map((x) => x.id));
                          }}
                        >
                          <IconArrowUp size={15} />
                        </button>
                        <button
                          className="btn btn-icon"
                          aria-label="Di chuyển xuống"
                          disabled={idx === playlistSongs.length - 1}
                          onClick={async () => {
                            const copy = [...playlistSongs];
                            [copy[idx], copy[idx + 1]] = [copy[idx + 1], copy[idx]];
                            setPlaylistSongs(copy);
                            await api.reorderPlaylistSongs(selectedPlaylist.id, copy.map((x) => x.id));
                          }}
                        >
                          <IconArrowDown size={15} />
                        </button>
                        <button
                          className="btn btn-danger"
                          onClick={async () => {
                            await api.removeSongFromPlaylist(selectedPlaylist.id, s.id);
                            await openPlaylistDetail(selectedPlaylist);
                          }}
                        >
                          Xoá
                        </button>
                      </>
                    )
                  )}
                </div>
              </>
            ) : (
              <>
                <div className="header-row">
                  <h1>Playlist</h1>
                  <button className="btn" onClick={() => void runSync(false)} disabled={isSyncing}>
                    {isSyncing ? "Đang đồng bộ..." : "Đồng bộ ngay"}
                  </button>
                </div>

                <div className="song-row-panel">
                  <input
                    className="search-box"
                    style={{ marginBottom: 0, flex: 1 }}
                    placeholder="Tên playlist mới..."
                    value={newPlaylistName}
                    onChange={(e) => setNewPlaylistName(e.target.value)}
                  />
                  <label style={{ display: "flex", alignItems: "center", gap: 6, fontSize: "0.85rem" }}>
                    <input
                      type="checkbox"
                      checked={newPlaylistOffline}
                      onChange={(e) => setNewPlaylistOffline(e.target.checked)}
                    />
                    Offline
                  </label>
                  <button
                    className="btn btn-accent"
                    onClick={async () => {
                      const trimmed = newPlaylistName.trim();
                      if (!trimmed) return;
                      await api.createPlaylist(trimmed, newPlaylistOffline);
                      setNewPlaylistName("");
                      setNewPlaylistOffline(false);
                      await loadPlaylists();
                    }}
                  >
                    Tạo
                  </button>
                </div>

                <div className="song-list">
                  {playlists.map((pl) => (
                    <div key={pl.id} className="song-row">
                      <div className="song-left" onClick={() => void openPlaylistDetail(pl)}>
                        <div className="thumb">
                          {pl.is_offline_pinned ? <IconOffline size={16} /> : <IconPlaylist size={16} />}
                        </div>
                        <div className="song-meta">
                          <div className="song-title">{pl.name}</div>
                          <div className="song-sub">
                            {pl.song_count} bài {pl.is_offline_pinned ? "• Group Offline (Pin vĩnh viễn)" : ""}
                          </div>
                        </div>
                      </div>
                      <div className="song-actions">
                        <button
                          className="btn"
                          onClick={async () => {
                            const renamed = window.prompt("Tên playlist mới:", pl.name);
                            if (renamed && renamed.trim()) {
                              await api.updatePlaylist(pl.id, { name: renamed.trim() });
                              await loadPlaylists();
                            }
                          }}
                        >
                          Đổi tên
                        </button>
                        <button
                          className="btn btn-danger"
                          onClick={async () => {
                            await api.deletePlaylist(pl.id);
                            await loadPlaylists();
                          }}
                        >
                          Xoá
                        </button>
                      </div>
                    </div>
                  ))}
                </div>
              </>
            )}
          </>
        )}

        {tab === "history" && (
          <>
            <div className="header-row">
              <h1>Lịch sử nghe</h1>
              <button className="btn" onClick={() => void loadHistory()}>Làm mới</button>
            </div>

            {history.continue_listening.length > 0 && (
              <>
                <div className="section-title">Tiếp tục nghe</div>
                <div className="song-list">
                  {history.continue_listening.map((item) =>
                    renderSongRow(
                      { ...item.song, source_note: `Dừng ở ${formatTime(item.position_sec)}` },
                      history.continue_listening.map((x) => x.song)
                    )
                  )}
                </div>
              </>
            )}

            {history.recent.length > 0 && (
              <>
                <div className="section-title">Nghe gần đây</div>
                <div className="song-list">
                  {history.recent.map((item) =>
                    renderSongRow(item.song, history.recent.map((x) => x.song))
                  )}
                </div>
              </>
            )}

            {history.most_played.length > 0 && (
              <>
                <div className="section-title">Nghe nhiều nhất</div>
                <div className="song-list">
                  {history.most_played.map((item) =>
                    renderSongRow(
                      { ...item.song, source_note: `${item.play_count} lượt nghe` },
                      history.most_played.map((x) => x.song)
                    )
                  )}
                </div>
              </>
            )}
          </>
        )}
        </div>
      </main>

      <footer className="player-bar">
        <div className="song-left" style={{ cursor: "default" }}>
          {currentSong?.thumbnail_url ? (
            <img className="thumb" src={currentSong.thumbnail_url} alt="" loading="lazy" decoding="async" />
          ) : (
            <div className="thumb">
              <IconMusic size={16} />
            </div>
          )}
          <div className="song-meta">
            <div className="song-title">
              {isPreparing ? "Đang tải cache..." : currentSong?.title ?? "Chưa phát bài nào"}
            </div>
            <div className="song-sub">{currentSong?.artist ?? "Chọn bài hát để phát"}</div>
          </div>
        </div>

        <div className="player-controls">
          <div className="control-buttons">
            <button
              className={`btn btn-icon ${isShuffle ? "btn-accent" : ""}`}
              onClick={toggleShuffle}
              title="Trộn bài"
              aria-label="Trộn bài"
            >
              <IconShuffle size={16} />
            </button>
            <button className="btn btn-icon" aria-label="Bài trước" onClick={prevTrack}>
              <IconPrev size={16} />
            </button>
            <button
              className="btn btn-icon btn-accent"
              aria-label={isPlaying ? "Tạm dừng" : "Phát"}
              onClick={togglePlayPause}
              disabled={!currentSong || isPreparing}
            >
              {isPlaying ? <IconPause size={16} /> : <IconPlay size={16} />}
            </button>
            <button className="btn btn-icon" aria-label="Bài tiếp" onClick={() => nextTrack(false)}>
              <IconNext size={16} />
            </button>
            <button
              className={`btn btn-icon ${repeatMode !== "off" ? "btn-accent" : ""}`}
              onClick={cycleRepeat}
              title="Lặp lại"
              aria-label="Lặp lại"
            >
              {repeatMode === "one" ? <IconRepeatOne size={16} /> : <IconRepeat size={16} />}
            </button>
          </div>
          <div className="seek-row">
            <span>{formatTime(currentTime)}</span>
            <input
              type="range"
              aria-label="Tiến độ phát"
              min={0}
              max={Math.max(1, duration)}
              value={Math.min(currentTime, Math.max(1, duration))}
              onChange={(e) => {
                const target = Number(e.target.value);
                setCurrentTime(target);
                if (audioRef.current) audioRef.current.currentTime = target;
              }}
            />
            <span>{formatTime(duration)}</span>
          </div>
        </div>

        <div style={{ display: "flex", justifyContent: "flex-end", gap: 8 }}>
          <button className="btn" onClick={() => setIsQueueOpen(true)}>
            <IconQueue size={15} />
            <span>Hàng đợi ({queue.length})</span>
          </button>
        </div>
      </footer>

      {songForPlaylist && (
        <div className="modal-backdrop" onClick={() => setSongForPlaylist(null)}>
          <div className="modal" onClick={(e) => e.stopPropagation()}>
            <h2>Thêm vào Playlist</h2>
            <div className="song-sub">{songForPlaylist.title}</div>
            <div className="song-list">
              {playlists.map((pl) => (
                <button
                  key={pl.id}
                  className="btn"
                  style={{ textAlign: "left" }}
                  onClick={async () => {
                    await api.addSongToPlaylist(pl.id, songForPlaylist);
                    await loadPlaylists();
                    showToast(`Đã thêm vào "${pl.name}"`);
                    setSongForPlaylist(null);
                  }}
                >
                  {pl.name} {pl.is_offline_pinned ? "(Offline)" : ""}
                </button>
              ))}
            </div>
            <button className="btn" onClick={() => setSongForPlaylist(null)}>Đóng</button>
          </div>
        </div>
      )}

      {isQueueOpen && (
        <div className="modal-backdrop" onClick={() => setIsQueueOpen(false)}>
          <div className="modal" onClick={(e) => e.stopPropagation()}>
            <h2>Hàng đợi ({queue.length})</h2>
            <div className="song-list">
              {queue.map((s, idx) => (
                <div key={`${s.id}_${idx}`} className={`song-row ${idx === currentIndex ? "current" : ""}`}>
                  <div
                    className="song-left"
                    onClick={() => {
                      setCurrentIndex(idx);
                      void startQueueIndex(queue, idx, 0, false);
                    }}
                  >
                    <div className="song-meta">
                      <div className="song-title">{s.title}</div>
                      <div className="song-sub">{s.artist}</div>
                    </div>
                  </div>
                  <button
                    className="btn btn-icon btn-danger"
                    aria-label="Xoá khỏi hàng đợi"
                    onClick={() => {
                      const nextQ = queue.filter((_, i) => i !== idx);
                      setQueue(nextQ);
                      if (idx < currentIndex) setCurrentIndex(currentIndex - 1);
                    }}
                  >
                    <IconClose size={14} />
                  </button>
                </div>
              ))}
            </div>
            <button className="btn" onClick={() => setIsQueueOpen(false)}>Đóng</button>
          </div>
        </div>
      )}

      {isSyncOpen && (
        <div className="modal-backdrop" onClick={() => setIsSyncOpen(false)}>
          <div className="modal" onClick={(e) => e.stopPropagation()}>
            <h2>Đồng bộ Playlist (Cloudflare D1)</h2>
            <input
              className="search-box"
              style={{ marginBottom: 0 }}
              placeholder="https://easily-listen-sync.easilylisten-personal.workers.dev"
              value={syncUrlInput}
              onChange={(e) => setSyncUrlInput(e.target.value)}
            />
            <input
              className="search-box"
              style={{ marginBottom: 0 }}
              type="password"
              placeholder={syncConfig.has_token ? "Đã lưu SYNC_TOKEN (nhập mới nếu muốn đổi)" : "Nhập SYNC_TOKEN"}
              value={syncTokenInput}
              onChange={(e) => setSyncTokenInput(e.target.value)}
            />
            {syncConfig.last_synced_at && (
              <div className="song-sub">
                Đồng bộ lần cuối: {new Date(syncConfig.last_synced_at * 1000).toLocaleString("vi-VN")}
              </div>
            )}
            <div style={{ display: "flex", gap: 8, justifyContent: "flex-end" }}>
              <button className="btn" onClick={() => setIsSyncOpen(false)}>Đóng</button>
              <button
                className="btn btn-accent"
                disabled={isSyncing}
                onClick={async () => {
                  await api.saveSyncConfig(syncUrlInput, syncTokenInput);
                  setSyncTokenInput("");
                  await runSync(false);
                }}
              >
                {isSyncing ? "Đang đồng bộ..." : "Lưu & Đồng bộ ngay"}
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
