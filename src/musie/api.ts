// Everything the web app asks of Musie's server, through the same-origin proxy at /api/musie.

export type Track = {
  videoId: string;
  title: string;
  channel: string;
  thumbnailUrl?: string | null;
  durationSeconds?: number | null;
};
export type Scorecard = { id: string; videoId: string; query: string; score: number; reasons: string[]; tags: string[] };
export type Pick = { track: Track; scorecard?: Scorecard | null };
export type SearchResponse = { query: string; interpretation: string; playlistName: string; moodTags: string[]; picks: Pick[] };
export type PlaylistSummary = {
  id: string;
  name: string;
  mood: string;
  description: string;
  isGenerated: boolean;
  trackCount: number;
  updatedAt: string;
};
export type PlaylistDetail = PlaylistSummary & { items: Pick[] };
export type InspiredSong = {
  title: string;
  artist: string;
  year?: number | null;
  album?: string | null;
  artworkUrl?: string | null;
  videoId?: string | null;
  durationSeconds?: number | null;
};
export type MoodPlaylist = { name: string; brief: string; songs: InspiredSong[]; tunedBy?: number | null };
export type FriendNowPlaying = { videoId: string; title: string; artist: string; artworkUrl?: string | null; playing: boolean };
export type Friend = { id: string; name?: string | null; nowPlaying?: FriendNowPlaying | null; updatedAt?: number | null; live: boolean };
export type FriendProfile = { code: string; name?: string | null };
export type Health = { ok: boolean; database: boolean; openai: boolean; youtube: boolean };

const BASE = "/api/musie";
const TOKEN_KEY = "musie.token";

export class APIError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

let registering: Promise<string> | null = null;

async function perform<T>(method: string, path: string, body?: unknown, token?: string): Promise<T> {
  let res: Response;
  try {
    res = await fetch(BASE + path, {
      method,
      headers: {
        ...(token ? { "X-Musie-Token": token } : {}),
        ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
      },
      body: body !== undefined ? JSON.stringify(body) : null,
    });
  } catch {
    throw new APIError(0, "Can't reach Musie right now. Check your connection.");
  }
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new APIError(res.status, data?.error ?? `Something went wrong (${res.status}).`);
  return data as T;
}

async function deviceToken(): Promise<string> {
  const saved = localStorage.getItem(TOKEN_KEY);
  if (saved) return saved;
  registering ??= perform<{ token: string }>("POST", "/register", {})
    .then((r) => {
      localStorage.setItem(TOKEN_KEY, r.token);
      return r.token;
    })
    .finally(() => {
      registering = null;
    });
  return registering;
}

async function send<T>(method: string, path: string, body?: unknown): Promise<T> {
  const token = await deviceToken();
  try {
    return await perform<T>(method, path, body, token);
  } catch (e) {
    // The server forgot this browser: register again once.
    if (e instanceof APIError && e.status === 401) {
      localStorage.removeItem(TOKEN_KEY);
      return perform<T>(method, path, body, await deviceToken());
    }
    throw e;
  }
}

export const api = {
  health: () => perform<Health>("GET", "/health"),
  songs: (query: string) => send<SearchResponse>("POST", "/songs", { query }),
  trending: () => send<{ picks: Pick[] }>("GET", "/trending").then((r) => r.picks),
  moodPlaylist: (mood: string, fresh: boolean) => send<MoodPlaylist>("POST", "/moods/playlist", { mood, fresh }),
  moodFeedback: (mood: string, title: string, artist: string, signal: "played" | "skipped" | "liked") =>
    send("POST", "/moods/feedback", { mood, title, artist, signal }).catch(() => undefined),
  playInspired: (songs: InspiredSong[]) =>
    send<{ picks: Pick[]; missing: { title: string; artist: string }[] }>("POST", "/inspired/play", {
      songs: songs.slice(0, 4).map((s) => ({ title: s.title, artist: s.artist })),
    }),
  playlists: () => send<{ playlists: PlaylistSummary[] }>("GET", "/playlists").then((r) => r.playlists),
  playlist: (id: string) => send<PlaylistDetail>("GET", `/playlists/${id}`),
  createPlaylist: (name: string, mood: string, description: string, picks: Pick[]) =>
    send<PlaylistDetail>("POST", "/playlists", {
      name,
      mood,
      description,
      items: picks.map((p) => ({ videoId: p.track.videoId, ...(p.scorecard ? { scorecardId: p.scorecard.id } : {}) })),
    }),
  generatePlaylist: (mood: string | null) => send<PlaylistDetail>("POST", "/playlists/generate", { mood: mood ?? "" }),
  deletePlaylist: (id: string) => send("DELETE", `/playlists/${id}`),
  logPlay: (p: Pick, query?: string | null) =>
    send("POST", "/history", {
      videoId: p.track.videoId,
      ...(p.scorecard ? { scorecardId: p.scorecard.id } : {}),
      ...(query ? { query } : {}),
    }).catch(() => undefined),
  history: () => send<{ items: { playedAt: string; track: Track; scorecard?: Scorecard | null }[] }>("GET", "/history").then((r) => r.items),
  likes: () => send<{ items: { likedAt: string; track: Track }[] }>("GET", "/likes").then((r) => r.items),
  setLiked: (liked: boolean, videoId: string) => send("POST", "/likes", { videoId, liked }),
  friendProfile: () => send<FriendProfile>("GET", "/friends/me"),
  setFriendName: (name: string) => send<FriendProfile>("POST", "/friends/me", { name }),
  friends: () => send<{ friends: Friend[] }>("GET", "/friends").then((r) => r.friends),
  addFriend: (code: string) =>
    send<{ friend: Friend }>("POST", "/friends", { code: code.toUpperCase().replace(/[^A-Z0-9]/g, "") }).then((r) => r.friend),
  removeFriend: (id: string) => send("DELETE", `/friends/${id}`),
  shareNowPlaying: (song: { videoId: string; title: string; artist: string; artworkUrl?: string | null | undefined; playing: boolean; duration: number } | null) =>
    send("POST", "/now-playing", song ?? { clear: true }).catch(() => undefined),
};

export function formatDuration(seconds: number): string {
  if (!isFinite(seconds) || seconds <= 0) return "0:00";
  const t = Math.floor(seconds);
  const h = Math.floor(t / 3600), m = Math.floor((t % 3600) / 60), s = t % 60;
  return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}` : `${m}:${String(s).padStart(2, "0")}`;
}

export function ago(seconds: number, now = Date.now() / 1000): string {
  const d = Math.max(0, now - seconds);
  if (d < 60) return "just now";
  if (d < 3600) return `${Math.floor(d / 60)} min ago`;
  if (d < 86400) return `${Math.floor(d / 3600)} hr ago`;
  const days = Math.floor(d / 86400);
  return days === 1 ? "1 day ago" : `${days} days ago`;
}

export function thumb(t: Track): string {
  return t.thumbnailUrl || `https://i.ytimg.com/vi/${t.videoId}/hqdefault.jpg`;
}
