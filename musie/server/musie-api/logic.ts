// Pure helpers for musie-api. No network or database access here, so they are unit tested
// with `deno test` (logic_test.ts).

export type Candidate = {
  videoId: string;
  title: string;
  channel: string;
  description: string;
  thumbnailUrl: string | null;
  durationSeconds: number | null;
  publishedAt: string | null;
};

export type Score = { videoId: string; score: number; reasons: string[]; tags: string[] };

export type SearchPlan = {
  interpretation: string;
  queries: string[];
  moodTags: string[];
  playlistName: string;
};

export class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

/** Collapses whitespace, strips control characters and caps the length of user text. */
export function cleanText(value: unknown, max: number): string {
  return String(value ?? "")
    .replace(/[\u0000-\u001f\u007f]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, max);
}

/** YouTube durations look like PT1H2M3S. Returns seconds, or null when unreadable. */
export function parseIsoDuration(value: string | null | undefined): number | null {
  if (!value) return null;
  const m = /^P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$/.exec(value);
  if (!m || value === "P" || value === "PT") return null;
  const [, d, h, min, s] = m.map((x) => (x ? Number(x) : 0));
  return (d ?? 0) * 86400 + (h ?? 0) * 3600 + (min ?? 0) * 60 + (s ?? 0);
}

/** Songs and music videos, not 10-hour loops, compilations or 20-second clips. */
export function isSongLength(seconds: number | null): boolean {
  if (seconds === null) return true;
  return seconds >= 75 && seconds <= 15 * 60;
}

/** YouTube titles arrive HTML-escaped. */
export function decodeEntities(text: string): string {
  return text
    .replace(/&#39;/g, "'")
    .replace(/&quot;/g, '"')
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&amp;/g, "&");
}

export function cacheKey(query: string): string {
  return query.toLowerCase().replace(/\s+/g, " ").trim();
}

/** Validates the model's search plan; falls back to the raw mood when it is unusable. */
export function sanitizePlan(raw: unknown, mood: string): SearchPlan {
  const r = (raw ?? {}) as Record<string, unknown>;
  const queries = Array.isArray(r.queries)
    ? [...new Set(r.queries.map((q) => cleanText(q, 80)).filter((q) => q.length > 1))].slice(0, 3)
    : [];
  const tags = Array.isArray(r.moodTags) ? r.moodTags.map((t) => cleanText(t, 24).toLowerCase()).filter(Boolean).slice(0, 6) : [];
  return {
    interpretation: cleanText(r.interpretation, 200) || `Music for "${mood}"`,
    queries: queries.length > 0 ? queries : [`${mood} music`],
    moodTags: tags,
    playlistName: cleanText(r.playlistName, 40) || titleCase(mood).slice(0, 40),
  };
}

export function titleCase(text: string): string {
  return text.replace(/\b\w/g, (c) => c.toUpperCase());
}

/**
 * Keeps only scores for videos we actually offered the model, clamps them to 0...100 and gives
 * every candidate a scorecard (unscored ones get 0 so they sink to the bottom), best first.
 */
export function sanitizeScores(raw: unknown, candidates: Candidate[]): Score[] {
  const known = new Set(candidates.map((c) => c.videoId));
  const list = Array.isArray((raw as Record<string, unknown>)?.scores) ? ((raw as Record<string, unknown>).scores as unknown[]) : [];
  const byId = new Map<string, Score>();
  for (const item of list) {
    const s = (item ?? {}) as Record<string, unknown>;
    const id = String(s.videoId ?? "");
    if (!known.has(id) || byId.has(id)) continue;
    const n = Number(s.score);
    const reasons = Array.isArray(s.reasons) ? s.reasons.map((x) => cleanText(x, 140)).filter(Boolean).slice(0, 3) : [];
    const tags = Array.isArray(s.tags) ? s.tags.map((x) => cleanText(x, 24).toLowerCase()).filter(Boolean).slice(0, 4) : [];
    byId.set(id, {
      videoId: id,
      score: Number.isFinite(n) ? Math.max(0, Math.min(100, Math.round(n))) : 0,
      reasons: reasons.length > 0 ? reasons : ["Matched your search on YouTube"],
      tags,
    });
  }
  const scores = candidates.map(
    (c) => byId.get(c.videoId) ?? { videoId: c.videoId, score: 0, reasons: ["Not scored by the AI"], tags: [] },
  );
  // Stable sort: ties keep YouTube's own order.
  return scores.map((s, i) => ({ s, i })).sort((a, b) => b.s.score - a.s.score || a.i - b.i).map(({ s }) => s);
}

/** Interleaves results from several YouTube queries, dropping duplicates and excluded ids. */
export function mergeCandidates(lists: Candidate[][], exclude: Set<string>, limit: number): Candidate[] {
  const out: Candidate[] = [];
  const seen = new Set<string>(exclude);
  const longest = Math.max(0, ...lists.map((l) => l.length));
  for (let i = 0; i < longest && out.length < limit; i++) {
    for (const list of lists) {
      const c = list[i];
      if (!c || seen.has(c.videoId) || !isSongLength(c.durationSeconds)) continue;
      seen.add(c.videoId);
      out.push(c);
      if (out.length >= limit) break;
    }
  }
  return out;
}

/** A mood built from what the listener liked, for "auto mix" playlists. */
export function moodFromLikes(titles: string[]): string | null {
  const picks = titles.map((t) => cleanText(t, 60)).filter(Boolean).slice(0, 5);
  if (picks.length === 0) return null;
  return `songs with the same feel as: ${picks.join("; ")}`;
}

/** Sliding-window limiter per device, per isolate, so one phone cannot run up the API bills. */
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

export const PLAN_SCHEMA = {
  name: "search_plan",
  strict: true,
  schema: {
    type: "object",
    additionalProperties: false,
    required: ["interpretation", "queries", "moodTags", "playlistName"],
    properties: {
      interpretation: { type: "string" },
      queries: { type: "array", items: { type: "string" } },
      moodTags: { type: "array", items: { type: "string" } },
      playlistName: { type: "string" },
    },
  },
};

export const SCORE_SCHEMA = {
  name: "relevance_scores",
  strict: true,
  schema: {
    type: "object",
    additionalProperties: false,
    required: ["scores"],
    properties: {
      scores: {
        type: "array",
        items: {
          type: "object",
          additionalProperties: false,
          required: ["videoId", "score", "reasons", "tags"],
          properties: {
            videoId: { type: "string" },
            score: { type: "integer" },
            reasons: { type: "array", items: { type: "string" } },
            tags: { type: "array", items: { type: "string" } },
          },
        },
      },
    },
  },
};

export const PLAN_PROMPT = `You turn a listener's mood or scene into YouTube searches for music.
Return:
- interpretation: one sentence describing the sound you are going for (tempo, genre, energy, era).
- queries: 2 or 3 short YouTube search queries (artist names, genres, or song styles) that will find real songs and official music videos matching the mood. Prefer "official video", "official audio" or artist names over vague words. Each query is different.
- moodTags: 3 to 5 lower-case tags.
- playlistName: a short evocative playlist title, at most 32 characters, no emoji.
If the input names a specific song or artist, search for that directly.`;

export const SCORE_PROMPT = `You rate how well each YouTube video fits a listener's music request.
Score 0-100: 90+ is a perfect fit for the mood and is a real song or music video; 60-89 fits well; 30-59 is loosely related; below 30 does not fit, is not music, is a reaction, tutorial, karaoke, podcast, compilation, or is a cover when an original fits better.
For every video give 2 short reasons (at most 12 words each) that a listener would find useful, naming the mood qualities (tempo, instruments, lyrics theme, era), and 1 to 3 lower-case tags.
Return one entry per video id given, using the exact ids.`;
