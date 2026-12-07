// Pure helpers for musie-friends, unit tested with `deno test friends_test.ts`.

/** No 0/O or 1/I, so a code read aloud or typed is never mistaken. */
export const FRIEND_CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

export class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

/** Collapses whitespace, strips control characters and caps the length of user text. */
export function cleanText(value: unknown, max: number): string {
  const text = String(value ?? "")
    .replace(/[\u0000-\u001f\u007f]/g, " ")
    .replace(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g, "")
    .replace(/\s+/g, " ")
    .trim();
  return Array.from(text).slice(0, max).join("");
}

export function newFriendCode(random: (n: number) => Uint8Array = (n) => crypto.getRandomValues(new Uint8Array(n))): string {
  return Array.from(random(6), (b) => FRIEND_CODE_ALPHABET[b % FRIEND_CODE_ALPHABET.length]).join("");
}

/** "k7q-4f2" → "K7Q4F2"; anything that isn't six letters and digits → "". */
export function normalizeFriendCode(value: unknown): string {
  const code = String(value ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  return code.length === 6 ? code : "";
}

export interface NowPlaying {
  videoId: string;
  title: string;
  artist: string;
  artworkUrl: string | null;
  playing: boolean;
  duration: number | null;
}

/** What a device sends to /now-playing, cleaned; null clears it. */
export function cleanNowPlaying(body: Record<string, unknown>): NowPlaying | null {
  if (body.clear === true) return null;
  const videoId = String(body.videoId ?? "");
  if (!/^[A-Za-z0-9_-]{11}$/.test(videoId)) return null;
  const art = typeof body.artworkUrl === "string" && /^https:\/\//.test(body.artworkUrl) ? body.artworkUrl.slice(0, 500) : null;
  const duration = Number(body.duration);
  return {
    videoId,
    title: cleanText(body.title, 200),
    artist: cleanText(body.artist, 200),
    artworkUrl: art,
    playing: body.playing === true,
    duration: Number.isFinite(duration) && duration > 0 ? Math.min(duration, 6 * 3600) : null,
  };
}

/** Still playing if they said so and the song can't have ended yet (with a little grace). */
export function isListening(np: NowPlaying | null, at: Date | null, now = new Date()): boolean {
  if (!np || !np.playing || !at) return false;
  const limit = Math.min((np.duration ?? 600) + 120, 1800) * 1000;
  return now.getTime() - at.getTime() < limit;
}

export type FriendRow = {
  id: string;
  display_name: string | null;
  now_playing: NowPlaying | null;
  now_playing_at: Date | string | null;
  avatar_at?: Date | string | null;
};

/** Profile photos are small square JPEGs the app makes; anything bigger or not a JPEG is refused. */
export const AVATAR_MAX_BYTES = 60_000;

/** A base64 JPEG from the app → its bytes; null clears the photo; undefined means it's not acceptable. */
export function decodeAvatar(value: unknown): Uint8Array | null | undefined {
  if (value === null) return null;
  if (typeof value !== "string" || value.length === 0 || value.length > Math.ceil(AVATAR_MAX_BYTES / 3) * 4 + 4) return undefined;
  let bytes: Uint8Array;
  try {
    bytes = Uint8Array.from(atob(value), (c) => c.charCodeAt(0));
  } catch {
    return undefined;
  }
  if (bytes.length < 100 || bytes.length > AVATAR_MAX_BYTES) return undefined;
  if (bytes[0] !== 0xff || bytes[1] !== 0xd8 || bytes[2] !== 0xff) return undefined;
  return bytes;
}

function seconds(value: Date | string | null | undefined): number | null {
  return value ? Math.floor(new Date(value).getTime() / 1000) : null;
}

export function friendDTO(row: FriendRow, now = new Date()) {
  const at = row.now_playing_at ? new Date(row.now_playing_at) : null;
  return {
    id: row.id,
    name: row.display_name,
    nowPlaying: row.now_playing ?? null,
    updatedAt: at ? at.getTime() / 1000 : null,
    live: isListening(row.now_playing, at, now),
    avatarAt: seconds(row.avatar_at),
  };
}

/** Sliding-window limiter per key, per isolate. */
export class RateLimiter {
  private hits = new Map<string, number[]>();
  constructor(private limit: number, private windowMs: number) {}
  allow(key: string, now = Date.now()): boolean {
    const recent = (this.hits.get(key) ?? []).filter((t) => now - t < this.windowMs);
    if (recent.length >= this.limit) {
      this.hits.set(key, recent);
      return false;
    }
    recent.push(now);
    this.hits.set(key, recent);
    return true;
  }
}
