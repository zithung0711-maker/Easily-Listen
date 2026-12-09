from __future__ import annotations

import asyncio
import time
from typing import Any

import httpx

from . import db, providers


async def sync_now() -> dict[str, Any]:
    base_url = db.get_setting("sync_url", "").strip().rstrip("/")
    token = db.get_setting("sync_token", "").strip()
    if not base_url or not token:
        return {"ok": False, "error": "Chưa cấu hình Sync URL hoặc Token"}

    headers = {"Authorization": f"Bearer {token}"}
    async with httpx.AsyncClient(timeout=20.0, headers=headers) as client:
        # 1. Push local playlists + songs + tombstones
        playlists = db.fetch_playlists()
        p_updated = db.get_json_setting("playlist_updated_at", {})
        ps_updated = db.get_json_setting("ps_updated_at", {})
        now_sec = int(time.time())

        remote_playlists: list[dict[str, Any]] = []
        remote_songs: dict[str, dict[str, Any]] = {}
        remote_ps: list[dict[str, Any]] = []

        for pl in playlists:
            pid = pl["id"]
            u_at = int(p_updated.get(pid) or pl["created_at"])
            remote_playlists.append(
                {
                    "id": pid,
                    "name": pl["name"],
                    "is_offline_pinned": 1 if pl["is_offline_pinned"] else 0,
                    "created_at": int(pl["created_at"]),
                    "updated_at": u_at,
                    "deleted_at": None,
                }
            )
            songs = db.fetch_playlist_songs(pid)
            for idx, song in enumerate(songs):
                remote_songs[song["id"]] = {
                    "id": song["id"],
                    "source": song["source"],
                    "resolved_via": song.get("resolved_via"),
                    "title": song["title"],
                    "artist": song.get("artist"),
                    "album": song.get("album"),
                    "duration_sec": float(song.get("duration") or 0),
                    "thumbnail_url": song.get("thumbnail_url"),
                    "youtube_video_id": song.get("youtube_video_id"),
                    "stream_url": song.get("stream_url"),
                    "updated_at": max(u_at, int(song.get("added_at") or now_sec)),
                }
                ps_key = f"{pid}|{song['id']}"
                remote_ps.append(
                    {
                        "playlist_id": pid,
                        "song_id": song["id"],
                        "position": idx,
                        "updated_at": int(ps_updated.get(ps_key) or u_at),
                        "deleted_at": None,
                    }
                )

        for pid, d_at in db.get_json_setting("sync_deleted_playlists", {}).items():
            remote_playlists.append(
                {
                    "id": pid,
                    "name": "",
                    "is_offline_pinned": 0,
                    "created_at": int(d_at),
                    "updated_at": int(d_at),
                    "deleted_at": int(d_at),
                }
            )

        for composite, d_at in db.get_json_setting("sync_deleted_playlist_songs", {}).items():
            if "|" not in composite:
                continue
            pid, sid = composite.split("|", 1)
            remote_ps.append(
                {
                    "playlist_id": pid,
                    "song_id": sid,
                    "position": 0,
                    "updated_at": max(int(d_at), now_sec - 1),
                    "deleted_at": int(d_at),
                }
            )

        push_resp = await client.post(
            f"{base_url}/sync",
            json={
                "songs": list(remote_songs.values()),
                "playlists": remote_playlists,
                "playlistSongs": remote_ps,
            },
        )
        push_resp.raise_for_status()
        db.set_json_setting("sync_deleted_playlists", {})
        db.set_json_setting("sync_deleted_playlist_songs", {})

        # 2. Pull remote snapshot
        pull_resp = await client.get(f"{base_url}/sync", params={"since": "0"})
        pull_resp.raise_for_status()
        snapshot = pull_resp.json()

    for rs in snapshot.get("songs") or []:
        existing = db.fetch_song(rs["id"])
        if existing and existing.get("source") == "local":
            continue
        fallback_stream = rs.get("stream_url") or (
            f"https://www.youtube.com/watch?v={rs['youtube_video_id']}" if rs.get("youtube_video_id") else None
        )
        db.upsert_song(
            {
                "id": rs["id"],
                "source": rs["source"],
                "resolved_via": rs.get("resolved_via"),
                "title": rs["title"],
                "artist": rs.get("artist") or "Không rõ nghệ sĩ",
                "album": rs.get("album"),
                "duration": float(rs.get("duration_sec") or 0),
                "thumbnail_url": rs.get("thumbnail_url"),
                "file_path": None,
                "stream_url": fallback_stream,
                "youtube_video_id": rs.get("youtube_video_id"),
                "added_at": int(rs.get("updated_at") or time.time()),
            }
        )

    ps_by_playlist: dict[str, list[dict[str, Any]]] = {}
    for ps in snapshot.get("playlistSongs") or []:
        if ps.get("deleted_at") is None:
            ps_by_playlist.setdefault(ps["playlist_id"], []).append(ps)

    active_count = 0
    offline_pins_to_cache: list[tuple[str, list[dict[str, Any]]]] = []
    for rp in snapshot.get("playlists") or []:
        pid = rp["id"]
        if rp.get("deleted_at") is not None:
            db.delete_playlist(pid)
            continue
        active_count += 1
        pinned = bool(rp.get("is_offline_pinned"))
        db.upsert_playlist_from_sync(pid, rp["name"], pinned, int(rp["created_at"]))
        ordered_ids = [
            item["song_id"]
            for item in sorted(ps_by_playlist.get(pid, []), key=lambda x: int(x.get("position", 0)))
        ]
        db.replace_playlist_songs_from_sync(pid, ordered_ids)
        if pinned:
            offline_pins_to_cache.append((pid, db.fetch_playlist_songs(pid)))

    if offline_pins_to_cache:
        asyncio.create_task(_background_pin_download(offline_pins_to_cache))

    now = int(time.time())
    db.set_setting("sync_last_at", str(now))
    return {"ok": True, "synced_at": now, "playlists": active_count}


async def _background_pin_download(batches: list[tuple[str, list[dict[str, Any]]]]) -> None:
    for pid, songs in batches:
        for song in songs:
            try:
                await providers.prepare_song_cache(song, pinned_by_playlist_id=pid)
            except Exception:
                continue
