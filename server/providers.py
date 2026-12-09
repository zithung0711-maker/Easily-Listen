from __future__ import annotations

import asyncio
import hashlib
import json
import os
import plistlib
import re
import time
from pathlib import Path
from typing import Any

import httpx
import yt_dlp

from . import db

REPO_ROOT = Path(__file__).resolve().parent.parent
LOCAL_EXTS = {".mp3", ".m4a", ".aac", ".wav", ".flac", ".ogg", ".opus"}


def _sha256(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _safe_name(value: str) -> str:
    return "".join(c if c.isalnum() or c in "_-" else "_" for c in value)


# ---- Local Scanner ----

def scan_local_music() -> list[dict[str, Any]]:
    db.ensure_dirs()
    songs: list[dict[str, Any]] = []
    for path in db.MUSIC_DIR.rglob("*"):
        if not path.is_file() or path.suffix.lower() not in LOCAL_EXTS:
            continue
        rel = str(path.relative_to(db.MUSIC_DIR)).replace("\\", "/")
        song_id = "local_" + _sha256("EasilyListen/Music/" + rel)
        song = {
            "id": song_id,
            "source": "local",
            "resolved_via": None,
            "title": path.stem,
            "artist": "Thư viện máy tính",
            "album": path.parent.name if path.parent != db.MUSIC_DIR else None,
            "duration": 0.0,
            "thumbnail_url": None,
            "file_path": str(path),
            "stream_url": None,
            "youtube_video_id": None,
            "source_note": None,
        }
        db.upsert_song(song)
        songs.append(song)
    return sorted(songs, key=lambda s: s["title"].lower())


# ---- YouTube (yt-dlp) ----

def search_youtube_sync(query: str, limit: int = 20) -> list[dict[str, Any]]:
    cleaned = query.strip()
    if not cleaned:
        return []
    key = _sha256(f"youtube|{cleaned.lower()}")
    cached = db.get_search_cache(key)
    if cached:
        return cached

    opts = {
        "quiet": True,
        "no_warnings": True,
        "extract_flat": True,
        "skip_download": True,
    }
    with yt_dlp.YoutubeDL(opts) as ydl:
        info = ydl.extract_info(f"ytsearch{limit}:{cleaned}", download=False)

    results: list[dict[str, Any]] = []
    for entry in (info or {}).get("entries") or []:
        vid = entry.get("id")
        if not vid:
            continue
        thumbs = entry.get("thumbnails") or []
        thumb = thumbs[-1].get("url") if thumbs else f"https://i.ytimg.com/vi/{vid}/hqdefault.jpg"
        results.append(
            {
                "id": f"youtube_{vid}",
                "source": "youtube",
                "resolved_via": None,
                "title": entry.get("title") or "YouTube Audio",
                "artist": entry.get("channel") or entry.get("uploader") or "YouTube",
                "album": None,
                "duration": float(entry.get("duration") or 0),
                "thumbnail_url": thumb,
                "stream_url": f"https://www.youtube.com/watch?v={vid}",
                "youtube_video_id": vid,
                "source_note": None,
            }
        )

    if results:
        db.save_search_cache(key, "youtube", results)
    return results


def download_audio_via_ytdlp_sync(url: str, song_id: str) -> Path:
    db.ensure_dirs()
    safe_id = _safe_name(song_id)
    for existing in db.CACHE_AUDIO_DIR.glob(f"{safe_id}.*"):
        if existing.is_file() and existing.stat().st_size > 0:
            return existing

    out_tmpl = str(db.CACHE_AUDIO_DIR / f"{safe_id}.%(ext)s")
    opts = {
        "quiet": True,
        "no_warnings": True,
        "format": "bestaudio[ext=m4a]/bestaudio/best",
        "outtmpl": out_tmpl,
        "noplaylist": True,
    }
    with yt_dlp.YoutubeDL(opts) as ydl:
        ydl.download([url])

    for created in db.CACHE_AUDIO_DIR.glob(f"{safe_id}.*"):
        if created.is_file() and created.stat().st_size > 0:
            return created
    raise RuntimeError("yt-dlp không tải được file âm thanh")


# ---- SoundCloud (Public client_id + 3 fallbacks + SNIP fallback + 429 60s backoff) ----

class SoundCloudNoticeError(Exception):
    pass


_sc_backoff_until: float = 0.0


def _extract_sc_client_id_from_text(text: str) -> str | None:
    m1 = re.search(r"""client_id["' ]?\s*[:=]\s*["']([a-zA-Z0-9]{32})["']""", text)
    if m1:
        return m1.group(1)

    m2 = re.search(r"""apiClient\.id\s*=\s*["']([a-zA-Z0-9]{32})["']""", text)
    if m2:
        return m2.group(1)

    m3 = re.search(r"""__sc_hydration\s*=\s*(\[.*?\]);""", text, re.DOTALL)
    if m3:
        try:
            payload = json.loads(m3.group(1))

            def walk(obj: Any) -> str | None:
                if isinstance(obj, dict):
                    cid = obj.get("client_id")
                    if isinstance(cid, str) and len(cid) == 32 and cid.isalnum():
                        return cid
                    for v in obj.values():
                        hit = walk(v)
                        if hit:
                            return hit
                elif isinstance(obj, list):
                    for item in obj:
                        hit = walk(item)
                        if hit:
                            return hit
                return None

            return walk(payload)
        except Exception:
            pass
    return None


async def _fetch_fresh_sc_client_id(client: httpx.AsyncClient) -> str:
    global _sc_backoff_until
    resp = await client.get("https://soundcloud.com")
    if resp.status_code == 429:
        _sc_backoff_until = time.time() + 60
        raise SoundCloudNoticeError("Vui lòng đợi 1 phút")
    if resp.status_code >= 400:
        raise SoundCloudNoticeError("Không thể kết nối SoundCloud")

    html = resp.text
    direct = _extract_sc_client_id_from_text(html)
    if direct:
        db.set_setting("soundcloud_client_id", direct)
        return direct

    scripts = re.findall(r"""https://a-v2\.sndcdn\.com/assets/[^"'\s<>]+\.js""", html)
    for script_url in reversed(scripts[-8:]):
        try:
            js_resp = await client.get(script_url)
            if js_resp.status_code == 200:
                found = _extract_sc_client_id_from_text(js_resp.text)
                if found:
                    db.set_setting("soundcloud_client_id", found)
                    return found
        except Exception:
            continue

    raise SoundCloudNoticeError("Không thể kết nối SoundCloud")


async def _sc_get_json(url: str, params: dict[str, str] | None = None) -> dict[str, Any]:
    global _sc_backoff_until
    if time.time() < _sc_backoff_until:
        raise SoundCloudNoticeError("Vui lòng đợi 1 phút")

    headers = {
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/130.0.0.0 Safari/537.36"
    }
    async with httpx.AsyncClient(timeout=15.0, headers=headers, follow_redirects=True) as client:
        cid = db.get_setting("soundcloud_client_id") or await _fetch_fresh_sc_client_id(client)
        q_params = dict(params or {})
        q_params["client_id"] = cid
        resp = await client.get(url, params=q_params)

        if resp.status_code == 429:
            _sc_backoff_until = time.time() + 60
            raise SoundCloudNoticeError("Vui lòng đợi 1 phút")

        if resp.status_code == 401:
            db.set_setting("soundcloud_client_id", "")
            cid = await _fetch_fresh_sc_client_id(client)
            q_params["client_id"] = cid
            resp = await client.get(url, params=q_params)
            if resp.status_code == 429:
                _sc_backoff_until = time.time() + 60
                raise SoundCloudNoticeError("Vui lòng đợi 1 phút")
            if resp.status_code == 401:
                raise SoundCloudNoticeError("Không thể kết nối SoundCloud (401)")

        if resp.status_code >= 400:
            raise SoundCloudNoticeError("Không thể kết nối SoundCloud")
        return resp.json()


async def search_soundcloud(query: str, limit: int = 20) -> list[dict[str, Any]]:
    cleaned = query.strip()
    if not cleaned:
        return []
    key = _sha256(f"soundcloud|{cleaned.lower()}")
    cached = db.get_search_cache(key)
    if cached:
        return cached

    payload = await _sc_get_json(
        "https://api-v2.soundcloud.com/search/tracks",
        {"q": cleaned, "limit": str(limit)},
    )

    songs: list[dict[str, Any]] = []
    for track in payload.get("collection") or []:
        tid = track.get("id")
        if tid is None:
            continue
        artist = ((track.get("user") or {}).get("username") or "SoundCloud").strip()
        artwork = track.get("artwork_url")
        if artwork:
            artwork = artwork.replace("-large.", "-t300x300.")
        policy = (track.get("policy") or "").upper()
        permalink = track.get("permalink_url") or "https://soundcloud.com"
        duration = float(track.get("duration") or 0) / 1000.0

        if policy == "SNIP":
            songs.append(
                {
                    "id": f"soundcloud_{tid}",
                    "source": "soundcloud",
                    "resolved_via": "youtube",
                    "title": track.get("title") or "SoundCloud Track",
                    "artist": artist,
                    "album": None,
                    "duration": duration,
                    "thumbnail_url": artwork,
                    "stream_url": permalink,
                    "youtube_video_id": None,
                    "source_note": "Phát qua YouTube (bài gốc SoundCloud Go+)",
                }
            )
            continue

        songs.append(
            {
                "id": f"soundcloud_{tid}",
                "source": "soundcloud",
                "resolved_via": None,
                "title": track.get("title") or "SoundCloud Track",
                "artist": artist,
                "album": None,
                "duration": duration,
                "thumbnail_url": artwork,
                "stream_url": permalink,
                "youtube_video_id": None,
                "source_note": None,
            }
        )

    if songs:
        db.save_search_cache(key, "soundcloud", songs)
    return songs


# ---- Spotify (metadata-only) ----

_spotify_token: str | None = None
_spotify_token_exp: float = 0.0


def _load_spotify_credentials() -> tuple[str, str] | None:
    env_id = os.getenv("SPOTIFY_CLIENT_ID", "").strip()
    env_secret = os.getenv("SPOTIFY_CLIENT_SECRET", "").strip()
    if env_id and env_secret:
        return env_id, env_secret

    for candidate in (REPO_ROOT / "Config.plist", db.DATA_DIR / "Config.plist"):
        if candidate.is_file():
            try:
                with candidate.open("rb") as f:
                    plist = plistlib.load(f)
                cid = str(plist.get("SPOTIFY_CLIENT_ID") or "").strip()
                csec = str(plist.get("SPOTIFY_CLIENT_SECRET") or "").strip()
                if cid and csec:
                    return cid, csec
            except Exception:
                continue
    return None


async def search_spotify(query: str, limit: int = 20) -> list[dict[str, Any]]:
    global _spotify_token, _spotify_token_exp
    cleaned = query.strip()
    if not cleaned:
        return []

    creds = _load_spotify_credentials()
    if not creds:
        return []

    key = _sha256(f"spotify|{cleaned.lower()}")
    cached = db.get_search_cache(key)
    if cached:
        return cached

    async with httpx.AsyncClient(timeout=15.0) as client:
        if not _spotify_token or time.time() >= _spotify_token_exp - 30:
            token_resp = await client.post(
                "https://accounts.spotify.com/api/token",
                auth=creds,
                data={"grant_type": "client_credentials"},
            )
            if token_resp.status_code >= 400:
                return []
            tdata = token_resp.json()
            _spotify_token = tdata["access_token"]
            _spotify_token_exp = time.time() + float(tdata.get("expires_in", 3600))

        s_resp = await client.get(
            "https://api.spotify.com/v1/search",
            params={"q": cleaned, "type": "track", "limit": str(limit)},
            headers={"Authorization": f"Bearer {_spotify_token}"},
        )
        if s_resp.status_code >= 400:
            return []
        items = ((s_resp.json().get("tracks") or {}).get("items")) or []

    songs: list[dict[str, Any]] = []
    for t in items:
        tid = t.get("id")
        if not tid:
            continue
        artists = ", ".join(a.get("name", "") for a in (t.get("artists") or []) if a.get("name")) or "Spotify"
        album = t.get("album") or {}
        images = album.get("images") or []
        thumb = images[0].get("url") if images else None
        ext_url = (t.get("external_urls") or {}).get("spotify") or f"https://open.spotify.com/track/{tid}"
        songs.append(
            {
                "id": f"spotify_{tid}",
                "source": "spotify",
                "resolved_via": "youtube",
                "title": t.get("name") or "Spotify Track",
                "artist": artists,
                "album": album.get("name"),
                "duration": float(t.get("duration_ms") or 0) / 1000.0,
                "thumbnail_url": thumb,
                "stream_url": ext_url,
                "youtube_video_id": None,
                "source_note": "Tìm thấy trên Spotify, phát qua YouTube",
            }
        )

    if songs:
        db.save_search_cache(key, "spotify", songs)
    return songs


# ---- Pre-buffer & Resolve ----

async def prepare_song_cache(song: dict[str, Any], pinned_by_playlist_id: str | None = None) -> Path:
    song_id = song["id"]
    # 1. Local file trực tiếp
    if song.get("source") == "local" and song.get("file_path"):
        local_p = Path(song["file_path"])
        if local_p.is_file():
            return local_p

    # 2. Kiểm tra cache sẵn trên đĩa
    rec = db.get_cache_record(song_id)
    if rec:
        cached_p = db.DATA_DIR / rec["cache_path"]
        if cached_p.is_file() and cached_p.stat().st_size > 0:
            db.touch_cache_played(song_id)
            if pinned_by_playlist_id:
                db.set_cache_pin(song_id, pinned_by_playlist_id)
            return cached_p
        db.delete_cache_record(song_id)

    # 3. Xác định URL tải thật (Spotify / SoundCloud Go+ SNIP -> resolve qua YouTube)
    target_song = dict(song)
    download_url = song.get("stream_url")
    if song.get("resolved_via") == "youtube" or (song.get("source") == "spotify" and not song.get("youtube_video_id")):
        q = f"{song.get('artist', '')} {song.get('title', '')}".strip()
        yt_hits = await asyncio.to_thread(search_youtube_sync, q, 5)
        if not yt_hits:
            raise RuntimeError("Không tìm thấy bản phát thay thế trên YouTube")
        best = yt_hits[0]
        download_url = best["stream_url"]
        target_song["resolved_via"] = "youtube"
        target_song["youtube_video_id"] = best["youtube_video_id"]
        target_song["stream_url"] = download_url
    elif song.get("source") == "youtube" and song.get("youtube_video_id"):
        download_url = f"https://www.youtube.com/watch?v={song['youtube_video_id']}"

    if not download_url:
        raise RuntimeError("Bài hát không có URL phát hợp lệ")

    downloaded_path = await asyncio.to_thread(download_audio_via_ytdlp_sync, download_url, song_id)
    rel_cache = str(downloaded_path.relative_to(db.DATA_DIR)).replace("\\", "/")
    db.upsert_song(target_song)
    db.upsert_cache_record(
        song_id=song_id,
        cache_path=rel_cache,
        file_size_bytes=downloaded_path.stat().st_size,
        pinned_by_playlist_id=pinned_by_playlist_id,
    )
    return downloaded_path
