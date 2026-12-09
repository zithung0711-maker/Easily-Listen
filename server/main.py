from __future__ import annotations

import asyncio
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

from fastapi import Body, FastAPI, HTTPException, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from . import db, providers, sync_client

BASE_DIR = Path(__file__).resolve().parent
WEB_DIST_DIR = BASE_DIR.parent / "web" / "dist"


async def _periodic_cleanup_loop() -> None:
    while True:
        try:
            await asyncio.to_thread(db.cleanup_expired_cache, 30)
        except Exception:
            pass
        await asyncio.sleep(6 * 3600)


@asynccontextmanager
async def lifespan(_app: FastAPI):
    db.init_db()
    await asyncio.to_thread(providers.scan_local_music)
    cleanup_task = asyncio.create_task(_periodic_cleanup_loop())
    try:
        yield
    finally:
        cleanup_task.cancel()


app = FastAPI(title="Easily Listen Local Server", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


class PrepareRequest(BaseModel):
    song: dict[str, Any]


class HistoryProgressRequest(BaseModel):
    song: dict[str, Any]
    position_sec: float
    duration_sec: float
    session_id: int | None = None


class PlaylistCreateRequest(BaseModel):
    name: str
    is_offline_pinned: bool = False


class PlaylistUpdateRequest(BaseModel):
    name: str | None = None
    is_offline_pinned: bool | None = None


class AddPlaylistSongRequest(BaseModel):
    song: dict[str, Any]


class ReorderRequest(BaseModel):
    ordered_song_ids: list[str]


class SyncConfigRequest(BaseModel):
    sync_url: str
    sync_token: str


@app.get("/api/health")
def health() -> dict[str, Any]:
    return {"ok": True, "service": "easily-listen-local"}


@app.get("/api/library")
def get_library() -> dict[str, Any]:
    return {"songs": db.fetch_songs(source="local")}


@app.post("/api/library/scan")
async def rescan_library() -> dict[str, Any]:
    songs = await asyncio.to_thread(providers.scan_local_music)
    return {"songs": songs}


@app.get("/api/search")
async def search_music(
    q: str = Query(default=""),
    source: str | None = Query(default=None),
) -> dict[str, Any]:
    cleaned = q.strip()
    if not cleaned and source not in (None, "local"):
        return {"songs": [], "notice": None}

    async def run_local() -> tuple[list[dict[str, Any]], str | None]:
        return await asyncio.to_thread(db.search_songs_fts, cleaned, "local", 100), None

    async def run_youtube() -> tuple[list[dict[str, Any]], str | None]:
        if not cleaned:
            return [], None
        try:
            return await asyncio.to_thread(providers.search_youtube_sync, cleaned, 20), None
        except Exception:
            return [], None

    async def run_soundcloud() -> tuple[list[dict[str, Any]], str | None]:
        if not cleaned:
            return [], None
        try:
            return await providers.search_soundcloud(cleaned, 20), None
        except providers.SoundCloudNoticeError as exc:
            return [], str(exc)
        except Exception:
            return [], None

    async def run_spotify() -> tuple[list[dict[str, Any]], str | None]:
        if not cleaned:
            return [], None
        try:
            return await providers.search_spotify(cleaned, 20), None
        except Exception:
            return [], None

    tasks = []
    if source in (None, "local"):
        tasks.append(run_local())
    if source in (None, "youtube"):
        tasks.append(run_youtube())
    if source in (None, "soundcloud"):
        tasks.append(run_soundcloud())
    if source in (None, "spotify"):
        tasks.append(run_spotify())

    batches = await asyncio.gather(*tasks)
    seen_ids: set[str] = set()
    merged: list[dict[str, Any]] = []
    notices: list[str] = []

    for items, notice in batches:
        if notice:
            notices.append(notice)
        for song in items:
            sid = song["id"]
            if sid not in seen_ids:
                seen_ids.add(sid)
                merged.append(song)

    return {"songs": merged, "notice": notices[0] if notices else None}


@app.post("/api/songs/{song_id}/prepare")
async def prepare_song(song_id: str, payload: PrepareRequest) -> dict[str, Any]:
    song = dict(payload.song)
    song["id"] = song_id
    db.upsert_song(song)
    try:
        cached_path = await providers.prepare_song_cache(song)
    except providers.SoundCloudNoticeError as exc:
        raise HTTPException(status_code=429 if "1 phút" in str(exc) else 502, detail=str(exc))
    except Exception as exc:
        raise HTTPException(status_code=502, detail=str(exc))
    return {
        "cached": True,
        "audioUrl": f"/api/audio/{song_id}",
        "sizeBytes": cached_path.stat().st_size if cached_path.exists() else 0,
    }


@app.get("/api/audio/{song_id}")
def stream_cached_audio(song_id: str) -> FileResponse:
    song = db.fetch_song(song_id)
    if song and song.get("source") == "local" and song.get("file_path"):
        local_p = Path(song["file_path"])
        if local_p.is_file():
            return FileResponse(path=local_p)

    rec = db.get_cache_record(song_id)
    if rec:
        cached_p = db.DATA_DIR / rec["cache_path"]
        if cached_p.is_file():
            db.touch_cache_played(song_id)
            return FileResponse(path=cached_p)
    raise HTTPException(status_code=404, detail="Bài hát chưa được cache trên máy")


@app.get("/api/history")
def get_history() -> dict[str, Any]:
    return db.fetch_history_sections()


@app.post("/api/history/progress")
def post_history_progress(payload: HistoryProgressRequest) -> dict[str, Any]:
    db.upsert_song(payload.song)
    sid = db.record_history_progress(
        song_id=payload.song["id"],
        position_sec=payload.position_sec,
        duration_sec=payload.duration_sec,
        session_id=payload.session_id,
    )
    return {"session_id": sid}


@app.get("/api/playlists")
def list_playlists() -> dict[str, Any]:
    return {"playlists": db.fetch_playlists()}


@app.post("/api/playlists")
def create_playlist(payload: PlaylistCreateRequest) -> dict[str, Any]:
    name = payload.name.strip()
    if not name:
        raise HTTPException(status_code=400, detail="Tên playlist không được trống")
    created = db.create_playlist(name=name, is_offline_pinned=payload.is_offline_pinned)
    return {"playlist": created}


@app.patch("/api/playlists/{playlist_id}")
async def update_playlist(playlist_id: str, payload: PlaylistUpdateRequest) -> dict[str, Any]:
    db.update_playlist(
        playlist_id=playlist_id,
        name=payload.name.strip() if payload.name is not None else None,
        is_offline_pinned=payload.is_offline_pinned,
    )
    if payload.is_offline_pinned is True:
        songs = db.fetch_playlist_songs(playlist_id)
        asyncio.create_task(sync_client._background_pin_download([(playlist_id, songs)]))
    elif payload.is_offline_pinned is False:
        db.unpin_playlist_cache(playlist_id)
    return {"ok": True}


@app.delete("/api/playlists/{playlist_id}")
def remove_playlist(playlist_id: str) -> dict[str, Any]:
    db.delete_playlist(playlist_id)
    return {"ok": True}


@app.get("/api/playlists/{playlist_id}/songs")
def get_playlist_songs(playlist_id: str) -> dict[str, Any]:
    return {"songs": db.fetch_playlist_songs(playlist_id)}


@app.post("/api/playlists/{playlist_id}/songs")
async def add_playlist_song(playlist_id: str, payload: AddPlaylistSongRequest) -> dict[str, Any]:
    db.add_song_to_playlist(playlist_id, payload.song)
    playlists = [p for p in db.fetch_playlists() if p["id"] == playlist_id]
    if playlists and playlists[0]["is_offline_pinned"]:
        asyncio.create_task(sync_client._background_pin_download([(playlist_id, [payload.song])]))
    return {"ok": True}


@app.delete("/api/playlists/{playlist_id}/songs/{song_id}")
def delete_playlist_song(playlist_id: str, song_id: str) -> dict[str, Any]:
    db.remove_song_from_playlist(playlist_id, song_id)
    return {"ok": True}


@app.put("/api/playlists/{playlist_id}/reorder")
def reorder_playlist(playlist_id: str, payload: ReorderRequest) -> dict[str, Any]:
    db.reorder_playlist_songs(playlist_id, payload.ordered_song_ids)
    return {"ok": True}


@app.get("/api/sync/config")
def get_sync_config() -> dict[str, Any]:
    url = db.get_setting("sync_url", "")
    token = db.get_setting("sync_token", "")
    last_at = db.get_setting("sync_last_at", "")
    return {
        "sync_url": url,
        "has_token": bool(token),
        "last_synced_at": int(last_at) if last_at.isdigit() else None,
    }


@app.put("/api/sync/config")
def save_sync_config(payload: SyncConfigRequest = Body(...)) -> dict[str, Any]:
    db.set_setting("sync_url", payload.sync_url.strip())
    if payload.sync_token.strip():
        db.set_setting("sync_token", payload.sync_token.strip())
    return {"ok": True}


@app.post("/api/sync/now")
async def trigger_sync_now() -> dict[str, Any]:
    try:
        return await sync_client.sync_now()
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"Lỗi đồng bộ: {exc}")


@app.post("/api/cache/cleanup")
async def manual_cleanup() -> dict[str, Any]:
    removed = await asyncio.to_thread(db.cleanup_expired_cache, 30)
    return {"removed": removed}


if WEB_DIST_DIR.is_dir():
    if (WEB_DIST_DIR / "assets").is_dir():
        app.mount("/assets", StaticFiles(directory=str(WEB_DIST_DIR / "assets")), name="assets")

    @app.get("/{full_path:path}")
    def serve_spa(full_path: str) -> FileResponse:
        candidate = WEB_DIST_DIR / full_path
        if full_path and candidate.is_file():
            return FileResponse(candidate)
        return FileResponse(WEB_DIST_DIR / "index.html")
