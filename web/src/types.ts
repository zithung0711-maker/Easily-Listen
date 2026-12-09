export type SourceType = "local" | "youtube" | "soundcloud" | "spotify";

export interface Song {
  id: string;
  source: SourceType;
  resolved_via: SourceType | null;
  title: string;
  artist: string;
  album: string | null;
  duration: number;
  thumbnail_url: string | null;
  file_path?: string | null;
  stream_url?: string | null;
  youtube_video_id?: string | null;
  source_note?: string | null;
}

export interface Playlist {
  id: string;
  name: string;
  is_offline_pinned: boolean;
  created_at: number;
  song_count: number;
}

export interface HistoryResponse {
  continue_listening: Array<{
    history_id: number;
    played_at: number;
    position_sec: number;
    song: Song;
  }>;
  recent: Array<{
    history_id: number;
    played_at: number;
    position_sec: number;
    song: Song;
  }>;
  most_played: Array<{
    play_count: number;
    last_played_at: number;
    song: Song;
  }>;
}

export interface SyncConfig {
  sync_url: string;
  has_token: boolean;
  last_synced_at: number | null;
}
