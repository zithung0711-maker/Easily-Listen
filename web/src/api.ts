import { HistoryResponse, Playlist, Song, SourceType, SyncConfig } from "./types";

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(path, {
    headers: { "Content-Type": "application/json", ...(init?.headers || {}) },
    ...init,
  });
  if (!res.ok) {
    let message = `HTTP ${res.status}`;
    try {
      const body = await res.json();
      if (body?.detail) message = body.detail;
      else if (body?.error) message = body.error;
    } catch {
      // ignore JSON parse failure
    }
    throw new Error(message);
  }
  return res.json() as Promise<T>;
}

export const api = {
  getLibrary: () => request<{ songs: Song[] }>("/api/library"),
  scanLibrary: () => request<{ songs: Song[] }>("/api/library/scan", { method: "POST" }),
  search: (q: string, source?: SourceType) => {
    const params = new URLSearchParams({ q });
    if (source) params.set("source", source);
    return request<{ songs: Song[]; notice: string | null }>(`/api/search?${params.toString()}`);
  },
  prepareSong: (song: Song) =>
    request<{ cached: boolean; audioUrl: string; sizeBytes: number }>(
      `/api/songs/${encodeURIComponent(song.id)}/prepare`,
      { method: "POST", body: JSON.stringify({ song }) }
    ),
  getHistory: () => request<HistoryResponse>("/api/history"),
  reportProgress: (song: Song, position_sec: number, duration_sec: number, session_id: number | null) =>
    request<{ session_id: number | null }>("/api/history/progress", {
      method: "POST",
      body: JSON.stringify({ song, position_sec, duration_sec, session_id }),
    }),
  getPlaylists: () => request<{ playlists: Playlist[] }>("/api/playlists"),
  createPlaylist: (name: string, is_offline_pinned: boolean) =>
    request<{ playlist: Playlist }>("/api/playlists", {
      method: "POST",
      body: JSON.stringify({ name, is_offline_pinned }),
    }),
  updatePlaylist: (id: string, patch: { name?: string; is_offline_pinned?: boolean }) =>
    request<{ ok: boolean }>(`/api/playlists/${encodeURIComponent(id)}`, {
      method: "PATCH",
      body: JSON.stringify(patch),
    }),
  deletePlaylist: (id: string) =>
    request<{ ok: boolean }>(`/api/playlists/${encodeURIComponent(id)}`, { method: "DELETE" }),
  getPlaylistSongs: (id: string) =>
    request<{ songs: Song[] }>(`/api/playlists/${encodeURIComponent(id)}/songs`),
  addSongToPlaylist: (id: string, song: Song) =>
    request<{ ok: boolean }>(`/api/playlists/${encodeURIComponent(id)}/songs`, {
      method: "POST",
      body: JSON.stringify({ song }),
    }),
  removeSongFromPlaylist: (id: string, songId: string) =>
    request<{ ok: boolean }>(
      `/api/playlists/${encodeURIComponent(id)}/songs/${encodeURIComponent(songId)}`,
      { method: "DELETE" }
    ),
  reorderPlaylistSongs: (id: string, ordered_song_ids: string[]) =>
    request<{ ok: boolean }>(`/api/playlists/${encodeURIComponent(id)}/reorder`, {
      method: "PUT",
      body: JSON.stringify({ ordered_song_ids }),
    }),
  getSyncConfig: () => request<SyncConfig>("/api/sync/config"),
  saveSyncConfig: (sync_url: string, sync_token: string) =>
    request<{ ok: boolean }>("/api/sync/config", {
      method: "PUT",
      body: JSON.stringify({ sync_url, sync_token }),
    }),
  syncNow: () => request<{ ok: boolean; synced_at: number; playlists: number }>("/api/sync/now", { method: "POST" }),
  cleanupCache: () => request<{ removed: number }>("/api/cache/cleanup", { method: "POST" }),
};
