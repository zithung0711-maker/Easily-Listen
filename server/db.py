from __future__ import annotations

import json
import sqlite3
import threading
import time
import uuid
from pathlib import Path
from typing import Any

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "data"
MUSIC_DIR = DATA_DIR / "music"
CACHE_AUDIO_DIR = DATA_DIR / "cache" / "audio"
DB_PATH = DATA_DIR / "easily_listen.sqlite"

_WRITE_LOCK = threading.Lock()


def ensure_dirs() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    MUSIC_DIR.mkdir(parents=True, exist_ok=True)
    CACHE_AUDIO_DIR.mkdir(parents=True, exist_ok=True)


def get_conn() -> sqlite3.Connection:
    ensure_dirs()
    conn = sqlite3.connect(str(DB_PATH), check_same_thread=False, timeout=10.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode = WAL;")
    conn.execute("PRAGMA synchronous = NORMAL;")
    conn.execute("PRAGMA foreign_keys = ON;")
    conn.execute("PRAGMA busy_timeout = 5000;")
    return conn


def init_db() -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            version = conn.execute("PRAGMA user_version;").fetchone()[0]
            if version < 1:
                conn.executescript(
                    """
                    BEGIN TRANSACTION;

                    CREATE TABLE IF NOT EXISTS songs (
                        id TEXT PRIMARY KEY,
                        source TEXT NOT NULL,
                        resolved_via TEXT,
                        title TEXT NOT NULL,
                        artist TEXT,
                        album TEXT,
                        duration_sec REAL,
                        thumbnail_url TEXT,
                        file_path TEXT,
                        stream_url TEXT,
                        stream_expires_at INTEGER,
                        youtube_video_id TEXT,
                        added_at INTEGER NOT NULL
                    );

                    CREATE VIRTUAL TABLE IF NOT EXISTS songs_fts USING fts5(
                        title, artist, album, content='songs', content_rowid='rowid'
                    );

                    CREATE TRIGGER IF NOT EXISTS songs_ai AFTER INSERT ON songs BEGIN
                        INSERT INTO songs_fts(rowid, title, artist, album)
                        VALUES (new.rowid, new.title, new.artist, new.album);
                    END;

                    CREATE TRIGGER IF NOT EXISTS songs_ad AFTER DELETE ON songs BEGIN
                        INSERT INTO songs_fts(songs_fts, rowid, title, artist, album)
                        VALUES ('delete', old.rowid, old.title, old.artist, old.album);
                    END;

                    CREATE TRIGGER IF NOT EXISTS songs_au AFTER UPDATE ON songs BEGIN
                        INSERT INTO songs_fts(songs_fts, rowid, title, artist, album)
                        VALUES ('delete', old.rowid, old.title, old.artist, old.album);
                        INSERT INTO songs_fts(rowid, title, artist, album)
                        VALUES (new.rowid, new.title, new.artist, new.album);
                    END;

                    CREATE TABLE IF NOT EXISTS play_history (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        song_id TEXT NOT NULL,
                        played_at INTEGER NOT NULL,
                        position_sec REAL NOT NULL,
                        completed INTEGER NOT NULL DEFAULT 0,
                        context TEXT
                    );
                    CREATE INDEX IF NOT EXISTS idx_history_song ON play_history(song_id);
                    CREATE INDEX IF NOT EXISTS idx_history_time ON play_history(played_at DESC);

                    CREATE TABLE IF NOT EXISTS playlists (
                        id TEXT PRIMARY KEY,
                        name TEXT NOT NULL,
                        is_offline_pinned INTEGER NOT NULL DEFAULT 0,
                        created_at INTEGER NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS playlist_songs (
                        playlist_id TEXT NOT NULL,
                        song_id TEXT NOT NULL,
                        position INTEGER NOT NULL,
                        PRIMARY KEY (playlist_id, song_id)
                    );

                    CREATE TABLE IF NOT EXISTS audio_cache (
                        song_id TEXT PRIMARY KEY,
                        cache_path TEXT NOT NULL,
                        file_size_bytes INTEGER,
                        downloaded_at INTEGER NOT NULL,
                        last_played_at INTEGER NOT NULL,
                        pinned_by_playlist_id TEXT
                    );
                    CREATE INDEX IF NOT EXISTS idx_cache_last_played ON audio_cache(last_played_at);

                    CREATE TABLE IF NOT EXISTS search_cache (
                        query_key TEXT PRIMARY KEY,
                        source TEXT NOT NULL,
                        result_json TEXT NOT NULL,
                        cached_at INTEGER NOT NULL
                    );

                    CREATE TABLE IF NOT EXISTS app_settings (
                        key TEXT PRIMARY KEY,
                        value TEXT NOT NULL
                    );

                    PRAGMA user_version = 1;
                    COMMIT;
                    """
                )
        finally:
            conn.close()


# ---- Settings helpers ----

def get_setting(key: str, default: str = "") -> str:
    conn = get_conn()
    try:
        row = conn.execute("SELECT value FROM app_settings WHERE key = ?;", (key,)).fetchone()
        return str(row["value"]) if row else default
    finally:
        conn.close()


def set_setting(key: str, value: str) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute(
                """
                INSERT INTO app_settings (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value;
                """,
                (key, value),
            )
            conn.commit()
        finally:
            conn.close()


def get_json_setting(key: str, default: Any) -> Any:
    raw = get_setting(key, "")
    if not raw:
        return default
    try:
        return json.loads(raw)
    except Exception:
        return default


def set_json_setting(key: str, value: Any) -> None:
    set_setting(key, json.dumps(value, ensure_ascii=False))


# ---- Songs ----

def song_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
    return {
        "id": row["id"],
        "source": row["source"],
        "resolved_via": row["resolved_via"],
        "title": row["title"],
        "artist": row["artist"] or "Không rõ nghệ sĩ",
        "album": row["album"],
        "duration": float(row["duration_sec"] or 0),
        "thumbnail_url": row["thumbnail_url"],
        "file_path": row["file_path"],
        "stream_url": row["stream_url"],
        "stream_expires_at": row["stream_expires_at"],
        "youtube_video_id": row["youtube_video_id"],
        "added_at": int(row["added_at"] or 0),
        "source_note": None,
    }


def upsert_song(song: dict[str, Any]) -> None:
    now = int(time.time())
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute(
                """
                INSERT INTO songs (
                    id, source, resolved_via, title, artist, album,
                    duration_sec, thumbnail_url, file_path, stream_url,
                    stream_expires_at, youtube_video_id, added_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    source = excluded.source,
                    resolved_via = COALESCE(excluded.resolved_via, songs.resolved_via),
                    title = excluded.title,
                    artist = excluded.artist,
                    album = excluded.album,
                    duration_sec = CASE WHEN excluded.duration_sec > 0 THEN excluded.duration_sec ELSE songs.duration_sec END,
                    thumbnail_url = COALESCE(excluded.thumbnail_url, songs.thumbnail_url),
                    file_path = COALESCE(excluded.file_path, songs.file_path),
                    stream_url = COALESCE(excluded.stream_url, songs.stream_url),
                    stream_expires_at = COALESCE(excluded.stream_expires_at, songs.stream_expires_at),
                    youtube_video_id = COALESCE(excluded.youtube_video_id, songs.youtube_video_id);
                """,
                (
                    song["id"],
                    song["source"],
                    song.get("resolved_via"),
                    song["title"],
                    song.get("artist"),
                    song.get("album"),
                    float(song.get("duration") or 0),
                    song.get("thumbnail_url"),
                    song.get("file_path"),
                    song.get("stream_url"),
                    song.get("stream_expires_at"),
                    song.get("youtube_video_id"),
                    int(song.get("added_at") or now),
                ),
            )
            conn.commit()
        finally:
            conn.close()


def fetch_songs(source: str | None = None) -> list[dict[str, Any]]:
    conn = get_conn()
    try:
        if source:
            rows = conn.execute(
                "SELECT * FROM songs WHERE source = ? ORDER BY added_at DESC, title COLLATE NOCASE ASC;",
                (source,),
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT * FROM songs ORDER BY added_at DESC, title COLLATE NOCASE ASC;"
            ).fetchall()
        return [song_row_to_dict(r) for r in rows]
    finally:
        conn.close()


def fetch_song(song_id: str) -> dict[str, Any] | None:
    conn = get_conn()
    try:
        row = conn.execute("SELECT * FROM songs WHERE id = ? LIMIT 1;", (song_id,)).fetchone()
        return song_row_to_dict(row) if row else None
    finally:
        conn.close()


def search_songs_fts(query: str, source: str | None = None, limit: int = 100) -> list[dict[str, Any]]:
    cleaned = query.strip()
    if not cleaned:
        return fetch_songs(source=source)

    tokens = ["".join(ch for ch in part if ch.isalnum()) for part in cleaned.split()]
    tokens = [t for t in tokens if t]
    conn = get_conn()
    try:
        if tokens:
            expr = " ".join(f'"{t}"*' for t in tokens)
            if source:
                rows = conn.execute(
                    """
                    SELECT s.* FROM songs_fts f
                    JOIN songs s ON s.rowid = f.rowid
                    WHERE songs_fts MATCH ? AND s.source = ?
                    ORDER BY bm25(songs_fts) ASC
                    LIMIT ?;
                    """,
                    (expr, source, limit),
                ).fetchall()
            else:
                rows = conn.execute(
                    """
                    SELECT s.* FROM songs_fts f
                    JOIN songs s ON s.rowid = f.rowid
                    WHERE songs_fts MATCH ?
                    ORDER BY bm25(songs_fts) ASC
                    LIMIT ?;
                    """,
                    (expr, limit),
                ).fetchall()
        else:
            like = f"%{cleaned}%"
            rows = conn.execute(
                """
                SELECT * FROM songs
                WHERE (title LIKE ? OR artist LIKE ? OR album LIKE ?)
                """
                + (" AND source = ?" if source else "")
                + " LIMIT ?;",
                (like, like, like, source, limit) if source else (like, like, like, limit),
            ).fetchall()
        return [song_row_to_dict(r) for r in rows]
    finally:
        conn.close()


# ---- Search cache (TTL 7 ngày) ----

def get_search_cache(query_key: str, ttl_sec: int = 7 * 86400) -> list[dict[str, Any]] | None:
    conn = get_conn()
    try:
        row = conn.execute(
            "SELECT result_json, cached_at FROM search_cache WHERE query_key = ? LIMIT 1;",
            (query_key,),
        ).fetchone()
        if not row:
            return None
        if int(time.time()) - int(row["cached_at"]) > ttl_sec:
            with _WRITE_LOCK:
                conn.execute("DELETE FROM search_cache WHERE query_key = ?;", (query_key,))
                conn.commit()
            return None
        return json.loads(row["result_json"])
    finally:
        conn.close()


def save_search_cache(query_key: str, source: str, songs: list[dict[str, Any]]) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute(
                """
                INSERT INTO search_cache (query_key, source, result_json, cached_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(query_key) DO UPDATE SET
                    result_json = excluded.result_json,
                    cached_at = excluded.cached_at;
                """,
                (query_key, source, json.dumps(songs, ensure_ascii=False), int(time.time())),
            )
            conn.commit()
        finally:
            conn.close()


# ---- Cache offline 30 ngày & pin ----

def get_cache_record(song_id: str) -> dict[str, Any] | None:
    conn = get_conn()
    try:
        row = conn.execute("SELECT * FROM audio_cache WHERE song_id = ? LIMIT 1;", (song_id,)).fetchone()
        return dict(row) if row else None
    finally:
        conn.close()


def upsert_cache_record(song_id: str, cache_path: str, file_size_bytes: int, pinned_by_playlist_id: str | None = None) -> None:
    now = int(time.time())
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute(
                """
                INSERT INTO audio_cache (
                    song_id, cache_path, file_size_bytes, downloaded_at, last_played_at, pinned_by_playlist_id
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(song_id) DO UPDATE SET
                    cache_path = excluded.cache_path,
                    file_size_bytes = excluded.file_size_bytes,
                    last_played_at = excluded.last_played_at,
                    pinned_by_playlist_id = COALESCE(excluded.pinned_by_playlist_id, audio_cache.pinned_by_playlist_id);
                """,
                (song_id, cache_path, file_size_bytes, now, now, pinned_by_playlist_id),
            )
            conn.commit()
        finally:
            conn.close()


def touch_cache_played(song_id: str) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute("UPDATE audio_cache SET last_played_at = ? WHERE song_id = ?;", (int(time.time()), song_id))
            conn.commit()
        finally:
            conn.close()


def set_cache_pin(song_id: str, playlist_id: str | None) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute("UPDATE audio_cache SET pinned_by_playlist_id = ? WHERE song_id = ?;", (playlist_id, song_id))
            conn.commit()
        finally:
            conn.close()


def unpin_playlist_cache(playlist_id: str) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute("UPDATE audio_cache SET pinned_by_playlist_id = NULL WHERE pinned_by_playlist_id = ?;", (playlist_id,))
            conn.commit()
        finally:
            conn.close()


def cleanup_expired_cache(older_than_days: int = 30) -> int:
    cutoff = int(time.time()) - older_than_days * 86400
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            rows = conn.execute(
                "SELECT song_id, cache_path FROM audio_cache WHERE last_played_at < ? AND pinned_by_playlist_id IS NULL;",
                (cutoff,),
            ).fetchall()
            removed = 0
            for row in rows:
                target = DATA_DIR / row["cache_path"]
                if target.exists():
                    try:
                        target.unlink()
                    except OSError:
                        pass
                conn.execute("DELETE FROM audio_cache WHERE song_id = ?;", (row["song_id"],))
                removed += 1
            conn.commit()
            return removed
        finally:
            conn.close()


def delete_cache_record(song_id: str) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute("DELETE FROM audio_cache WHERE song_id = ?;", (song_id,))
            conn.commit()
        finally:
            conn.close()


# ---- History ----

def record_history_progress(song_id: str, position_sec: float, duration_sec: float, session_id: int | None = None) -> int | None:
    if position_sec <= 10 and session_id is None:
        return None
    completed = 1 if (duration_sec > 5 and position_sec >= duration_sec - 5) else 0
    now = int(time.time())
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            if session_id is None:
                cur = conn.execute(
                    "INSERT INTO play_history (song_id, played_at, position_sec, completed) VALUES (?, ?, ?, ?);",
                    (song_id, now, position_sec, completed),
                )
                conn.commit()
                return int(cur.lastrowid)
            conn.execute(
                "UPDATE play_history SET played_at = ?, position_sec = ?, completed = ? WHERE id = ?;",
                (now, position_sec, completed, session_id),
            )
            conn.commit()
            return session_id
        finally:
            conn.close()


def fetch_history_sections() -> dict[str, Any]:
    conn = get_conn()
    try:
        cont_rows = conn.execute(
            """
            SELECT h.id AS history_id, h.played_at, h.position_sec, h.completed, s.*
            FROM play_history h
            JOIN songs s ON s.id = h.song_id
            WHERE h.id IN (SELECT MAX(id) FROM play_history GROUP BY song_id)
              AND h.completed = 0 AND h.position_sec > 30
            ORDER BY h.played_at DESC LIMIT 20;
            """
        ).fetchall()

        recent_rows = conn.execute(
            """
            SELECT h.id AS history_id, h.played_at, h.position_sec, h.completed, s.*
            FROM play_history h
            JOIN songs s ON s.id = h.song_id
            ORDER BY h.played_at DESC, h.id DESC LIMIT 50;
            """
        ).fetchall()

        top_rows = conn.execute(
            """
            SELECT COUNT(*) AS play_count, MAX(h.played_at) AS last_played_at, s.*
            FROM play_history h
            JOIN songs s ON s.id = h.song_id
            GROUP BY h.song_id
            ORDER BY play_count DESC, last_played_at DESC LIMIT 30;
            """
        ).fetchall()

        return {
            "continue_listening": [
                {
                    "history_id": r["history_id"],
                    "played_at": r["played_at"],
                    "position_sec": r["position_sec"],
                    "song": song_row_to_dict(r),
                }
                for r in cont_rows
            ],
            "recent": [
                {
                    "history_id": r["history_id"],
                    "played_at": r["played_at"],
                    "position_sec": r["position_sec"],
                    "song": song_row_to_dict(r),
                }
                for r in recent_rows
            ],
            "most_played": [
                {
                    "play_count": r["play_count"],
                    "last_played_at": r["last_played_at"],
                    "song": song_row_to_dict(r),
                }
                for r in top_rows
            ],
        }
    finally:
        conn.close()


# ---- Playlists ----

def _mark_playlist_updated(playlist_id: str) -> None:
    data = get_json_setting("playlist_updated_at", {})
    data[playlist_id] = int(time.time())
    set_json_setting("playlist_updated_at", data)


def _mark_ps_updated(playlist_id: str, song_id: str) -> None:
    data = get_json_setting("ps_updated_at", {})
    data[f"{playlist_id}|{song_id}"] = int(time.time())
    set_json_setting("ps_updated_at", data)


def fetch_playlists() -> list[dict[str, Any]]:
    conn = get_conn()
    try:
        rows = conn.execute(
            """
            SELECT p.*, COUNT(ps.song_id) AS song_count
            FROM playlists p
            LEFT JOIN playlist_songs ps ON ps.playlist_id = p.id
            GROUP BY p.id
            ORDER BY p.created_at DESC;
            """
        ).fetchall()
        return [
            {
                "id": r["id"],
                "name": r["name"],
                "is_offline_pinned": bool(r["is_offline_pinned"]),
                "created_at": int(r["created_at"]),
                "song_count": int(r["song_count"]),
            }
            for r in rows
        ]
    finally:
        conn.close()


def create_playlist(name: str, is_offline_pinned: bool = False) -> dict[str, Any]:
    pid = str(uuid.uuid4()).upper()
    now = int(time.time())
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute(
                "INSERT INTO playlists (id, name, is_offline_pinned, created_at) VALUES (?, ?, ?, ?);",
                (pid, name, 1 if is_offline_pinned else 0, now),
            )
            conn.commit()
        finally:
            conn.close()
    _mark_playlist_updated(pid)
    return {
        "id": pid,
        "name": name,
        "is_offline_pinned": is_offline_pinned,
        "created_at": now,
        "song_count": 0,
    }


def update_playlist(playlist_id: str, name: str | None = None, is_offline_pinned: bool | None = None) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            if name is not None:
                conn.execute("UPDATE playlists SET name = ? WHERE id = ?;", (name, playlist_id))
            if is_offline_pinned is not None:
                conn.execute("UPDATE playlists SET is_offline_pinned = ? WHERE id = ?;", (1 if is_offline_pinned else 0, playlist_id))
            conn.commit()
        finally:
            conn.close()
    _mark_playlist_updated(playlist_id)


def delete_playlist(playlist_id: str) -> None:
    unpin_playlist_cache(playlist_id)
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute("DELETE FROM playlist_songs WHERE playlist_id = ?;", (playlist_id,))
            conn.execute("DELETE FROM playlists WHERE id = ?;", (playlist_id,))
            conn.commit()
        finally:
            conn.close()
    deleted = get_json_setting("sync_deleted_playlists", {})
    deleted[playlist_id] = int(time.time())
    set_json_setting("sync_deleted_playlists", deleted)


def fetch_playlist_songs(playlist_id: str) -> list[dict[str, Any]]:
    conn = get_conn()
    try:
        rows = conn.execute(
            """
            SELECT s.* FROM playlist_songs ps
            JOIN songs s ON s.id = ps.song_id
            WHERE ps.playlist_id = ?
            ORDER BY ps.position ASC;
            """,
            (playlist_id,),
        ).fetchall()
        return [song_row_to_dict(r) for r in rows]
    finally:
        conn.close()


def add_song_to_playlist(playlist_id: str, song: dict[str, Any]) -> None:
    upsert_song(song)
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            row = conn.execute(
                "SELECT COALESCE(MAX(position), -1) + 1 AS next_pos FROM playlist_songs WHERE playlist_id = ?;",
                (playlist_id,),
            ).fetchone()
            pos = int(row["next_pos"]) if row else 0
            conn.execute(
                "INSERT OR IGNORE INTO playlist_songs (playlist_id, song_id, position) VALUES (?, ?, ?);",
                (playlist_id, song["id"], pos),
            )
            conn.commit()
        finally:
            conn.close()
    _mark_ps_updated(playlist_id, song["id"])
    _mark_playlist_updated(playlist_id)


def remove_song_from_playlist(playlist_id: str, song_id: str) -> None:
    set_cache_pin(song_id, None)
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute("DELETE FROM playlist_songs WHERE playlist_id = ? AND song_id = ?;", (playlist_id, song_id))
            conn.commit()
        finally:
            conn.close()
    deleted = get_json_setting("sync_deleted_playlist_songs", {})
    deleted[f"{playlist_id}|{song_id}"] = int(time.time())
    set_json_setting("sync_deleted_playlist_songs", deleted)
    _mark_playlist_updated(playlist_id)


def reorder_playlist_songs(playlist_id: str, ordered_song_ids: list[str]) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            for idx, song_id in enumerate(ordered_song_ids):
                conn.execute(
                    "UPDATE playlist_songs SET position = ? WHERE playlist_id = ? AND song_id = ?;",
                    (idx, playlist_id, song_id),
                )
            conn.commit()
        finally:
            conn.close()
    for song_id in ordered_song_ids:
        _mark_ps_updated(playlist_id, song_id)
    _mark_playlist_updated(playlist_id)


def upsert_playlist_from_sync(pid: str, name: str, is_offline_pinned: bool, created_at: int) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute(
                """
                INSERT INTO playlists (id, name, is_offline_pinned, created_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    is_offline_pinned = excluded.is_offline_pinned;
                """,
                (pid, name, 1 if is_offline_pinned else 0, created_at),
            )
            conn.commit()
        finally:
            conn.close()


def replace_playlist_songs_from_sync(playlist_id: str, ordered_song_ids: list[str]) -> None:
    with _WRITE_LOCK:
        conn = get_conn()
        try:
            conn.execute("DELETE FROM playlist_songs WHERE playlist_id = ?;", (playlist_id,))
            for idx, song_id in enumerate(ordered_song_ids):
                conn.execute(
                    "INSERT OR IGNORE INTO playlist_songs (playlist_id, song_id, position) VALUES (?, ?, ?);",
                    (playlist_id, song_id, idx),
                )
            conn.commit()
        finally:
            conn.close()
