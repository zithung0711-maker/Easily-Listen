CREATE TABLE IF NOT EXISTS sync_songs (
    id TEXT PRIMARY KEY,
    source TEXT NOT NULL,
    resolved_via TEXT,
    title TEXT NOT NULL,
    artist TEXT,
    album TEXT,
    duration_sec REAL,
    thumbnail_url TEXT,
    youtube_video_id TEXT,
    stream_url TEXT,
    updated_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_sync_songs_updated ON sync_songs(updated_at);

CREATE TABLE IF NOT EXISTS sync_playlists (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    is_offline_pinned INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted_at INTEGER
);
CREATE INDEX IF NOT EXISTS idx_sync_playlists_updated ON sync_playlists(updated_at);

CREATE TABLE IF NOT EXISTS sync_playlist_songs (
    playlist_id TEXT NOT NULL,
    song_id TEXT NOT NULL,
    position INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    deleted_at INTEGER,
    PRIMARY KEY (playlist_id, song_id)
);
CREATE INDEX IF NOT EXISTS idx_sync_playlist_songs_updated ON sync_playlist_songs(updated_at);
