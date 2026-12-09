export interface Env {
  DB: D1Database;
  SYNC_TOKEN?: string;
}

interface SyncSong {
  id: string;
  source: string;
  resolved_via: string | null;
  title: string;
  artist: string | null;
  album: string | null;
  duration_sec: number | null;
  thumbnail_url: string | null;
  youtube_video_id: string | null;
  stream_url: string | null;
  updated_at: number;
}

interface SyncPlaylist {
  id: string;
  name: string;
  is_offline_pinned: number;
  created_at: number;
  updated_at: number;
  deleted_at: number | null;
}

interface SyncPlaylistSong {
  playlist_id: string;
  song_id: string;
  position: number;
  updated_at: number;
  deleted_at: number | null;
}

interface SyncPayload {
  songs?: SyncSong[];
  playlists?: SyncPlaylist[];
  playlistSongs?: SyncPlaylistSong[];
}

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization",
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      ...CORS_HEADERS,
    },
  });
}

function constantTimeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  if (ab.length !== bb.length) return false;
  let diff = 0;
  for (let i = 0; i < ab.length; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

function authorize(request: Request, env: Env): Response | null {
  const configured = env.SYNC_TOKEN?.trim();
  if (!configured) {
    return jsonResponse({ ok: false, error: "SYNC_TOKEN chưa được cấu hình" }, 503);
  }
  const authHeader = request.headers.get("Authorization") ?? "";
  if (!authHeader.startsWith("Bearer ")) {
    return jsonResponse({ ok: false, error: "Thiếu Bearer token" }, 401);
  }
  const provided = authHeader.slice("Bearer ".length).trim();
  if (!constantTimeEqual(provided, configured)) {
    return jsonResponse({ ok: false, error: "Token không hợp lệ" }, 401);
  }
  return null;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);

    if (request.method === "GET" && url.pathname === "/health") {
      return jsonResponse({ ok: true, service: "easily-listen-sync" });
    }

    if (url.pathname === "/sync") {
      const authError = authorize(request, env);
      if (authError) return authError;

      if (request.method === "GET") {
        const sinceRaw = url.searchParams.get("since") ?? "0";
        const since = Number.isFinite(Number(sinceRaw)) ? Math.max(0, Math.floor(Number(sinceRaw))) : 0;

        const [songsRes, playlistsRes, playlistSongsRes] = await env.DB.batch([
          env.DB.prepare(
            `SELECT id, source, resolved_via, title, artist, album, duration_sec,
                    thumbnail_url, youtube_video_id, stream_url, updated_at
             FROM sync_songs WHERE updated_at >= ? ORDER BY updated_at ASC`
          ).bind(since),
          env.DB.prepare(
            `SELECT id, name, is_offline_pinned, created_at, updated_at, deleted_at
             FROM sync_playlists WHERE updated_at >= ? ORDER BY created_at DESC`
          ).bind(since),
          env.DB.prepare(
            `SELECT playlist_id, song_id, position, updated_at, deleted_at
             FROM sync_playlist_songs WHERE updated_at >= ? ORDER BY position ASC`
          ).bind(since),
        ]);

        const serverTime = Math.floor(Date.now() / 1000);
        console.log(
          JSON.stringify({
            event: "sync_pull",
            since,
            songs: songsRes.results.length,
            playlists: playlistsRes.results.length,
            playlistSongs: playlistSongsRes.results.length,
          })
        );

        return jsonResponse({
          serverTime,
          songs: songsRes.results,
          playlists: playlistsRes.results,
          playlistSongs: playlistSongsRes.results,
        });
      }

      if (request.method === "POST") {
        let payload: SyncPayload;
        try {
          payload = (await request.json()) as SyncPayload;
        } catch {
          return jsonResponse({ ok: false, error: "JSON không hợp lệ" }, 400);
        }

        const songs = Array.isArray(payload.songs) ? payload.songs : [];
        const playlists = Array.isArray(payload.playlists) ? payload.playlists : [];
        const playlistSongs = Array.isArray(payload.playlistSongs) ? payload.playlistSongs : [];

        const statements: D1PreparedStatement[] = [];

        for (const s of songs) {
          statements.push(
            env.DB.prepare(
              `INSERT INTO sync_songs (
                 id, source, resolved_via, title, artist, album,
                 duration_sec, thumbnail_url, youtube_video_id, stream_url, updated_at
               ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
               ON CONFLICT(id) DO UPDATE SET
                 source = excluded.source,
                 resolved_via = excluded.resolved_via,
                 title = excluded.title,
                 artist = excluded.artist,
                 album = excluded.album,
                 duration_sec = excluded.duration_sec,
                 thumbnail_url = excluded.thumbnail_url,
                 youtube_video_id = excluded.youtube_video_id,
                 stream_url = excluded.stream_url,
                 updated_at = excluded.updated_at
               WHERE excluded.updated_at >= sync_songs.updated_at`
            ).bind(
              s.id,
              s.source,
              s.resolved_via ?? null,
              s.title,
              s.artist ?? null,
              s.album ?? null,
              s.duration_sec ?? 0,
              s.thumbnail_url ?? null,
              s.youtube_video_id ?? null,
              s.stream_url ?? null,
              Math.floor(s.updated_at)
            )
          );
        }

        for (const p of playlists) {
          statements.push(
            env.DB.prepare(
              `INSERT INTO sync_playlists (
                 id, name, is_offline_pinned, created_at, updated_at, deleted_at
               ) VALUES (?, ?, ?, ?, ?, ?)
               ON CONFLICT(id) DO UPDATE SET
                 name = excluded.name,
                 is_offline_pinned = excluded.is_offline_pinned,
                 updated_at = excluded.updated_at,
                 deleted_at = excluded.deleted_at
               WHERE excluded.updated_at >= sync_playlists.updated_at`
            ).bind(
              p.id,
              p.name,
              p.is_offline_pinned ? 1 : 0,
              Math.floor(p.created_at),
              Math.floor(p.updated_at),
              p.deleted_at != null ? Math.floor(p.deleted_at) : null
            )
          );
        }

        for (const ps of playlistSongs) {
          statements.push(
            env.DB.prepare(
              `INSERT INTO sync_playlist_songs (
                 playlist_id, song_id, position, updated_at, deleted_at
               ) VALUES (?, ?, ?, ?, ?)
               ON CONFLICT(playlist_id, song_id) DO UPDATE SET
                 position = excluded.position,
                 updated_at = excluded.updated_at,
                 deleted_at = excluded.deleted_at
               WHERE excluded.updated_at >= sync_playlist_songs.updated_at`
            ).bind(
              ps.playlist_id,
              ps.song_id,
              Math.floor(ps.position),
              Math.floor(ps.updated_at),
              ps.deleted_at != null ? Math.floor(ps.deleted_at) : null
            )
          );
        }

        if (statements.length > 0) {
          await env.DB.batch(statements);
        }

        const serverTime = Math.floor(Date.now() / 1000);
        console.log(
          JSON.stringify({
            event: "sync_push",
            songs: songs.length,
            playlists: playlists.length,
            playlistSongs: playlistSongs.length,
          })
        );

        return jsonResponse({
          ok: true,
          serverTime,
          counts: {
            songs: songs.length,
            playlists: playlists.length,
            playlistSongs: playlistSongs.length,
          },
        });
      }
    }

    return jsonResponse({ ok: false, error: "Not found" }, 404);
  },
};
