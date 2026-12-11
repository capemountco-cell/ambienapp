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
  /** All-time views, when the search answer shows them. */
  views?: number | null;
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
  const text = String(value ?? "")
    .replace(/[\u0000-\u001f\u007f]/g, " ")
    // Drop lone UTF-16 surrogates: Postgres rejects them in JSON ("Unicode low surrogate must follow a high surrogate").
    .replace(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g, "")
    .replace(/\s+/g, " ")
    .trim();
  // Cut by code points, never through the middle of an emoji.
  return Array.from(text).slice(0, max).join("");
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


// ---------- Song search relevance ----------

const STOPWORDS = new Set(["the", "a", "an", "by", "ft", "feat", "featuring", "and", "song", "songs", "music", "official", "video", "audio", "lyrics", "lyric", "new"]);

/** Lowercase, accent-free words, for comparing a search with a video's title and channel. */
export function words(text: string): string[] {
  return text
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, " ")
    .trim()
    .split(" ")
    .filter((w) => w.length > 0);
}

export function levenshtein(a: string, b: string): number {
  if (a === b) return 0;
  const prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    let last = prev[0];
    prev[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const tmp = prev[j];
      prev[j] = Math.min(prev[j] + 1, prev[j - 1] + 1, last + (a[i - 1] === b[j - 1] ? 0 : 1));
      last = tmp;
    }
  }
  return prev[b.length];
}

/** How well one typed word matches one word of a title: 1 exact, 0.9 a prefix of it, fuzzy for typos. */
function wordMatch(typed: string, word: string, isLast: boolean): number {
  if (typed === word) return 1;
  if (isLast && typed.length >= 2 && word.startsWith(typed)) return 0.9;
  if (typed.length >= 4 && word.includes(typed)) return 0.85;
  if (typed.length < 3) return 0;
  const ratio = 1 - levenshtein(typed, word) / Math.max(typed.length, word.length);
  return ratio >= 0.6 ? ratio : 0;
}

const PENALTIES: Array<{ pattern: RegExp; points: number; reason: string; tag: string }> = [
  { pattern: /\breact(ion|s|ing)?\b/, points: 45, reason: "A reaction video, not the song", tag: "reaction" },
  { pattern: /\b(tutorial|lesson|how to play|guitar chords|piano tutorial)\b/, points: 45, reason: "A lesson, not the song", tag: "tutorial" },
  { pattern: /\binterview\b|\bpodcast\b|\bbehind the scenes\b/, points: 40, reason: "Talk, not music", tag: "talk" },
  { pattern: /\bkaraoke\b/, points: 35, reason: "Karaoke version", tag: "karaoke" },
  { pattern: /\b(1|2|3|10) hours?\b|\bhour loop\b|\b loop\b/, points: 30, reason: "A loop, not the track", tag: "loop" },
  { pattern: /\b8d\b|\bnightcore\b/, points: 30, reason: "Altered version", tag: "altered" },
  { pattern: /\bslowed\b|\bsped up\b|\breverb\b/, points: 25, reason: "Slowed or sped-up edit", tag: "edit" },
  { pattern: /\bcover\b/, points: 25, reason: "A cover by someone else", tag: "cover" },
  { pattern: /\binstrumental\b/, points: 15, reason: "Instrumental only", tag: "instrumental" },
  { pattern: /\bremix\b/, points: 8, reason: "A remix", tag: "remix" },
];

export type SongScore = { score: number; reasons: string[]; tags: string[] };

/**
 * Musie's own relevance scorecard for a song search, 0–100: how well the title and channel match
 * what was typed (typos allowed), YouTube's own ranking, official uploads, and penalties for
 * reactions, covers, loops, lessons and the like unless the search asked for them.
 */
export function scoreSong(query: string, c: Candidate, rank: number): SongScore {
  const typed = words(query).filter((w) => !STOPWORDS.has(w));
  const titleWords = words(`${c.title} ${c.channel}`);
  const joinedTitle = titleWords.join("");
  const reasons: string[] = [];
  const tags: string[] = [];

  let coverage = 1;
  if (typed.length > 0) {
    const scores = typed.map((t, i) => Math.max(0, ...titleWords.map((w) => wordMatch(t, w, i === typed.length - 1))));
    coverage = scores.reduce((a, b) => a + b, 0) / typed.length;
    if (typed.length > 1 && joinedTitle.includes(typed.join(""))) coverage = 1;
  }
  let score = 15 + coverage * coverage * 60;
  if (coverage >= 0.95) reasons.push("Title matches your search");
  else if (coverage >= 0.6) reasons.push("Close match (typos allowed)");
  else reasons.push("Weak match to your search");

  const rankBoost = Math.max(0, 12 - rank * 1.5);
  score += rankBoost;
  if (rank === 0) reasons.push("YouTube's top result");

  const lowerTitle = c.title.toLowerCase();
  const official = / - topic$/i.test(c.channel) || /vevo$/i.test(c.channel) || /official (music )?(video|audio|visualizer)|v[ií]deo oficial|audio oficial/i.test(c.title);
  if (official) {
    score += 10;
    reasons.push("Official upload");
    tags.push("official");
  }

  const asked = ` ${typed.join(" ")} `;
  for (const p of PENALTIES) {
    // An official sped-up or slowed release is a song in its own right (often the popular one).
    if (p.tag === "edit" && official) continue;
    if (p.pattern.test(lowerTitle) && !p.pattern.test(asked)) {
      score -= p.points;
      reasons.push(p.reason);
      tags.push(p.tag);
    }
  }

  if (c.durationSeconds !== null && !isSongLength(c.durationSeconds)) {
    score -= 25;
    reasons.push("Not song length");
  }

  return { score: Math.max(0, Math.min(100, Math.round(score))), reasons: reasons.slice(0, 4), tags };
}

/** The lowest scorecard score a song search will ever show. */
export const MIN_SONG_SCORE = 50;

/** The lowest scorecard score for the fallback, when nothing could be confirmed as an official release. */
export const FALLBACK_SONG_SCORE = 35;

/**
 * When no video could be confirmed as an official release (Apple's catalog didn't answer, say), the
 * best-matching videos YouTube found anyway, best first, so a song search never comes back empty.
 * Reactions, covers, lessons, loops and the like score too low to make it.
 */
export function fallbackSongs(query: string, candidates: Candidate[], max = 5): { c: Candidate; score: number; reasons: string[] }[] {
  return candidates
    .map((c, rank) => ({ c, s: scoreSong(query, c, rank), rank }))
    .filter((x) => x.s.score >= FALLBACK_SONG_SCORE && isSongLength(x.c.durationSeconds) &&
      !x.s.tags.some((t) => ["reaction", "tutorial", "talk", "karaoke", "loop"].includes(t)))
    .sort((a, b) => b.s.score - a.s.score || (b.c.views ?? 0) - (a.c.views ?? 0) || a.rank - b.rank)
    .slice(0, max)
    .map((x) => ({ c: x.c, score: x.s.score, reasons: ["Best match on YouTube", ...x.s.reasons.slice(0, 2)] }));
}

// ---------- Official music: matching YouTube videos to Apple's catalog ----------

/** One song from Apple's iTunes Search API. */
export type CatalogSong = {
  trackName: string;
  artistName: string;
  collectionName: string;
  artworkUrl100: string | null;
  trackTimeMillis: number | null;
  releaseDate?: string | null;
  collectionId?: number | null;
};

export function catalogSongs(raw: unknown): CatalogSong[] {
  const results = (raw as { results?: unknown[] })?.results;
  if (!Array.isArray(results)) return [];
  return results.flatMap((r: any) =>
    typeof r?.trackName === "string" && typeof r?.artistName === "string"
      ? [{
        trackName: r.trackName,
        artistName: r.artistName,
        collectionName: typeof r.collectionName === "string" ? r.collectionName : "",
        artworkUrl100: typeof r.artworkUrl100 === "string" ? r.artworkUrl100 : null,
        trackTimeMillis: typeof r.trackTimeMillis === "number" ? r.trackTimeMillis : null,
        releaseDate: typeof r.releaseDate === "string" ? r.releaseDate : null,
        collectionId: typeof r.collectionId === "number" ? r.collectionId : null,
      }]
      : []
  );
}

const BRACKETS = /\s*[\(\[][^\)\]]*[\)\]]/g;

/** Words for matching: lower case, accents and bracketed parts removed. */
export function plainWords(text: string): string[] {
  return text.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(BRACKETS, " ")
    .split(/[^a-z0-9]+/).filter(Boolean);
}

/** Share of `wanted`'s words that appear in `candidate`. */
export function overlap(wanted: string, candidate: string): number {
  const w = new Set(plainWords(wanted));
  if (w.size === 0) return 0;
  const c = new Set(plainWords(candidate));
  let hit = 0;
  for (const x of w) if (c.has(x)) hit++;
  return hit / w.size;
}

/** "FUERZA REGIDA - QUE NO QUEDE HUELLA (LIVE SESSION)" on "FUERZA REGIDA" → song and artist guesses. */
export function guessSongArtist(title: string, channel: string): { song: string; artist: string } {
  let artist = channel.replace(/\s*-\s*topic$/i, "").replace(/vevo$/i, "").replace(/\s+official$/i, "").trim();
  let song = title.replace(BRACKETS, "").trim();
  const dash = song.match(/^(.+?)\s+[-–—|]\s+(.+)$/);
  if (dash) {
    artist = dash[1].trim();
    song = dash[2].trim();
  }
  song = song.replace(/\s+(ft\.?|feat\.?|featuring)\s.*$/i, "").replace(/\s*\|.*$/, "").trim();
  // The lead artist only: "Bad Bunny x Jhay Cortez", "Anuel AA ft De la Rose" → "Bad Bunny", "Anuel AA".
  artist = artist.replace(/\s+(ft\.?|feat\.?|featuring|x|&|with|y)\s.*$/i, "").replace(/\s*,.*$/, "").trim();
  return { song, artist };
}

/** Words that mark a release as a different version of a song. */
const VERSION = /\b(remix|live|acoustic|instrumental|sped up|slowed|karaoke|cover|a cappella|(?<!(?:album|single|radio|original|explicit|clean) )version)\b/i;

/** A clean song and artist name for display, from Apple's catalog or from an official YouTube upload. */
export type Release = { song: string; artist: string };

export type OfficialScore = { score: number; match: CatalogSong | null; release: Release | null; reasons: string[] };

const OFFICIAL_TITLE = /official (music )?(video|audio|visualizer|lyric video)|v[ií]deo oficial|audio oficial/i;

/** A video's clean name, when YouTube itself shows it is an official upload (no Apple match needed). */
function youtubeRelease(c: Candidate): { release: Release; reasons: string[] } | null {
  const { song, artist } = guessSongArtist(c.title, c.channel);
  if (!song || !artist) return null;
  const topic = / - topic$/i.test(c.channel);
  const vevo = /vevo$/i.test(c.channel);
  // "OFFSETYRN", "JTWORLD": the artist's name with a tag run into it is still their channel.
  const glued = (t: string) => plainKey(t).replace(/ /g, "");
  const artistGlued = glued(artist);
  const ownChannel = overlap(artist, c.channel) >= 0.5 || overlap(c.channel.replace(/\s+official$/i, ""), artist) >= 0.5 ||
    (artistGlued.length >= 3 && glued(c.channel).startsWith(artistGlued));
  // The artist's own channel name is cased as the artist writes it ("Bad Bunny", not "BAD BUNNY").
  const channelName = c.channel.replace(/\s*-\s*topic$/i, "").replace(/\s+official$/i, "").trim();
  if (topic) return { release: { song, artist: channelName }, reasons: ["Official artist channel (Topic)"] };
  if (vevo && ownChannel) return { release: { song, artist }, reasons: ["VEVO"] };
  if (ownChannel && OFFICIAL_TITLE.test(c.title)) return { release: { song, artist: channelName }, reasons: ["Official upload on the artist's channel"] };
  return null;
}

/**
 * How sure Musie is that a video is the official release of a real song, 0–100. It must match a song
 * in Apple's catalog (title and artist) or be an official upload (Topic, VEVO, or "Official Video" on
 * the artist's own channel); official channels, titles and a matching length add to the score, and
 * covers, reactions, edits, fan lyric videos and the like take away.
 */
export function officialScore(c: Candidate, catalog: CatalogSong[]): OfficialScore {
  const { song, artist } = guessSongArtist(c.title, c.channel);
  const fullTitle = `${c.title} ${c.channel}`;
  // The title without what follows "|" (often the album name).
  const mainTitle = c.title.replace(/\s*\|.*$/, "");
  let best: { fit: number; song: CatalogSong } | null = null;
  for (const s of catalog) {
    const titleFit = Math.max(overlap(song, s.trackName), overlap(s.trackName, song), overlap(s.trackName, mainTitle) === 1 ? 1 : 0);
    const artistFit = Math.max(overlap(s.artistName, fullTitle), overlap(artist, s.artistName));
    if (titleFit < 0.6 || artistFit < 0.5) continue;
    // A plain video is never labelled as a remix, live take or other version of the song.
    const version = s.trackName.match(VERSION);
    if (version && !new RegExp(`\\b${version[1]}\\b`, "i").test(c.title)) continue;
    const fit = titleFit * 2 + artistFit;
    if (!best || fit > best.fit) best = { fit, song: s };
  }
  const yt = best ? null : youtubeRelease(c);
  if (!best && !yt) return { score: 0, match: null, release: null, reasons: ["Not an official release"] };

  const reasons = best ? ["Released song in Apple's catalog"] : yt!.reasons;
  let score = best ? 55 : 50;
  if (/ - topic$/i.test(c.channel)) { score += 25; reasons.push("Official artist channel (Topic)"); }
  if (/vevo$/i.test(c.channel)) { score += 20; reasons.push("VEVO"); }
  if (OFFICIAL_TITLE.test(c.title)) { score += 15; reasons.push("Official upload"); }
  const releaseArtist = best ? best.song.artistName : yt!.release.artist;
  if (overlap(releaseArtist, c.channel) >= 0.5) { score += 10; reasons.push("Uploaded by the artist"); }
  const ms = best?.song.trackTimeMillis;
  if (ms && c.durationSeconds !== null && Math.abs(ms / 1000 - c.durationSeconds) <= 20) { score += 10; reasons.push("Same length as the release"); }
  const lowerTitle = c.title.toLowerCase();
  const releaseTitle = (best ? best.song.trackName : yt!.release.song).toLowerCase();
  for (const p of PENALTIES) {
    if (p.pattern.test(lowerTitle) && !p.pattern.test(releaseTitle)) { score -= p.points; reasons.push(p.reason); }
  }
  if (/\b(lyrics?|letra)\b/.test(lowerTitle) && !/official|oficial/.test(lowerTitle)) { score -= 20; reasons.push("Fan lyric video"); }
  if (c.durationSeconds !== null && !isSongLength(c.durationSeconds)) { score -= 25; reasons.push("Not song length"); }
  const release = best ? { song: best.song.trackName, artist: best.song.artistName } : yt!.release;
  return { score: Math.max(0, Math.min(100, score)), match: best?.song ?? null, release, reasons: [...new Set(reasons)] };
}

/** The lowest official-music score a video needs to be shown at all. */
export const MIN_OFFICIAL_SCORE = 60;

/** Apple's cover at a size that looks sharp on a phone. */
export function bigArtwork(url: string | null): string | null {
  return url ? url.replace(/\/\d+x\d+bb\./, "/600x600bb.") : null;
}

// ---------- "Inspired by": a playlist curated from the song that's playing ----------

export type InspiredSong = { title: string; artist: string; year: number | null; album: string | null; artworkUrl: string | null };
export type InspiredPlaylist = { seed: { title: string; artist: string }; name: string; brief: string; songs: InspiredSong[] };

export const INSPIRED_PROMPT = `You are a music curator who builds playlists inspired by one song.

First write the brief: one prompt, in exactly this style and length, for the song you are given (pick its real genre, era, themes, sound and peers):
"Create a pop playlist inspired by NSYNC's "Bye Bye Bye" — focus on early 2000s high-energy pop with breakup themes, danceable beats, and iconic boy/girl group energy. Include artists like Backstreet Boys, Britney Spears, Destiny's Child, Christina Aguilera, and Justin Timberlake. Prioritize empowering, catchy songs that were hits between 1999 and 2005."

Then follow your brief exactly and pick 20 songs:
- Real, released songs only, with their official title and the main credited artist as streaming services list them. Never invent a song.
- Studio versions: no live (en vivo), remix, sped up, cover or karaoke versions.
- Not the song you were given. At most one more song by its artist, and at most two songs by any one artist.
- Mostly well-known hits that match the brief, plus a few deeper cuts that fit the same sound.
- Keep the songs' language and region close to the given song's (a corrido playlist stays regional Mexican, K-pop stays K-pop).
- Order them so the playlist flows, starting with the closest match.
Also give the playlist a short name (2-5 words, no quotes, no song title).`;

export const INSPIRED_SCHEMA = {
  name: "inspired_playlist",
  strict: true,
  schema: {
    type: "object",
    additionalProperties: false,
    required: ["brief", "name", "songs"],
    properties: {
      brief: { type: "string" },
      name: { type: "string" },
      songs: {
        type: "array",
        items: {
          type: "object",
          additionalProperties: false,
          required: ["title", "artist", "year"],
          properties: { title: { type: "string" }, artist: { type: "string" }, year: { type: "integer" } },
        },
      },
    },
  },
};

/** The lead artist, as a key: "Becky G & NATTI NATASHA", "Becky G feat. X" → "becky g". */
export function leadArtistKey(artist: string): string {
  return plainWords(artist.replace(/\s+(&|x|feat\.?|ft\.?|featuring|with|y|and)\s.*$/i, "").replace(/\s*,.*$/, "")).join(" ");
}

/** Cleans the AI's playlist: drops the seed song, blanks and repeats, keeps at most `maxPerArtist` per (lead) artist and `max` in all. */
export function sanitizeInspired(raw: unknown, seed: { title: string; artist: string }, maxPerArtist = 2, max = 20): InspiredPlaylist {
  const r = (raw ?? {}) as { brief?: unknown; name?: unknown; songs?: unknown };
  const seedKey = plainWords(seed.title).join(" ");
  const seen = new Set<string>();
  const perArtist = new Map<string, number>();
  const songs: InspiredSong[] = [];
  for (const s of Array.isArray(r.songs) ? r.songs : []) {
    const title = cleanText((s as any)?.title, 100).replace(/^["“]|["”]$/g, "");
    const artist = cleanText((s as any)?.artist, 80);
    if (!title || !artist) continue;
    const titleKey = plainWords(title).join(" ");
    if (!titleKey || (titleKey === seedKey && overlap(seed.artist, artist) >= 0.5)) continue;
    const key = `${titleKey}|${plainWords(artist).join(" ")}`;
    if (seen.has(key)) continue;
    const artistKey = leadArtistKey(artist) || plainWords(artist).join(" ");
    if ((perArtist.get(artistKey) ?? 0) >= maxPerArtist) continue;
    seen.add(key);
    perArtist.set(artistKey, (perArtist.get(artistKey) ?? 0) + 1);
    const year = Number((s as any)?.year);
    songs.push({ title, artist, year: Number.isInteger(year) && year > 1900 && year < 2100 ? year : null, album: null, artworkUrl: null });
    if (songs.length >= max) break;
  }
  const name = cleanText(r.name, 40).replace(/^["“]|["”]$/g, "") || `Inspired by ${seed.title}`;
  return { seed, name, brief: cleanText(r.brief, 500), songs };
}

/**
 * A video a label posted for the song that was asked for ("Junior H - Culpable [Official Video]" on
 * Rancho Humilde): official title, the asked-for artist in the title, the asked-for song.
 */
export function labelRelease(c: Candidate, wanted: { title: string; artist: string }): Release | null {
  if (!OFFICIAL_TITLE.test(c.title) || !isSongLength(c.durationSeconds)) return null;
  const { song, artist } = guessSongArtist(c.title, c.channel);
  if (overlap(wanted.artist, artist) < 0.5 && overlap(artist, wanted.artist) < 0.5) return null;
  if (Math.max(overlap(wanted.title, song), overlap(song, wanted.title)) < 0.6) return null;
  return { song: wanted.title, artist: wanted.artist };
}

const LIVE_OR_EDIT = /\b(remix|live|en vivo|ao vivo|en directo|acoustic|ac[uú]stic[oa]|instrumental|sped up|slowed|karaoke)\b/i;

/**
 * The playlist to show: songs Apple's catalog confirmed (the AI sometimes invents a song or credits
 * the wrong artist), up to 15. If too few were confirmed, unconfirmed ones fill in after them.
 */
export function keepVerified<T>(songs: T[], verified: boolean[], max = 15, enough = 8): T[] {
  const yes = songs.filter((_, i) => verified[i]);
  if (yes.length >= enough) return yes.slice(0, max);
  return [...yes, ...songs.filter((_, i) => !verified[i])].slice(0, max);
}

/** Words every other band name has ("Grupo", "Banda", "Los"), which say nothing about who it is. */
const GENERIC_ARTIST_WORDS = new Set(["grupo", "banda", "los", "las", "la", "el", "the", "de", "del", "y", "and", "band", "conjunto", "sus", "feat", "ft", "with", "x"]);

/** Share of `wanted`'s distinctive artist words that appear in `candidate`. */
export function artistOverlap(wanted: string, candidate: string): number {
  const w = new Set(plainWords(wanted).filter((x) => !GENERIC_ARTIST_WORDS.has(x)));
  if (w.size === 0) return overlap(wanted, candidate);
  const c = new Set(plainWords(candidate));
  let hit = 0;
  for (const x of w) if (c.has(x)) hit++;
  return hit / w.size;
}

/** Apple's best entry for a song the AI named: the same title and artist, original versions first. */
export function catalogMatch(song: { title: string; artist: string }, catalog: CatalogSong[]): CatalogSong | null {
  let best: { s: CatalogSong; fit: number } | null = null;
  for (const s of catalog) {
    const titleFit = Math.max(overlap(song.title, s.trackName), overlap(s.trackName, song.title));
    const artistFit = Math.max(artistOverlap(song.artist, s.artistName), artistOverlap(s.artistName, song.artist));
    if (titleFit < 0.6 || artistFit < 0.5) continue;
    const versioned = LIVE_OR_EDIT.test(s.trackName) && !LIVE_OR_EDIT.test(song.title);
    const fit = titleFit + artistFit - (versioned ? 1 : 0);
    if (!best || fit > best.fit) best = { s, fit };
  }
  return best && best.fit >= 1.1 ? best.s : null;
}

/** Lower-case letters and digits only, accents dropped: for comparing names. */
export function plainKey(text: string): string {
  return text.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "").replace(/[^a-z0-9]+/g, " ").trim().slice(0, 80);
}

/** One key per song in Apple's catalog, the same for every album it appears on. */
export function songKey(s: { trackName: string; artistName: string }): string {
  return `${plainKey(s.artistName)}|${plainKey(s.trackName.replace(VERSION_SUFFIX, ""))}`;
}

const VERSION_SUFFIX = /\s*[\(\[](feat\.?|ft\.?|with)\b[^\)\]]*[\)\]]/gi;

/** Words in brackets (or after " - ") that mark another take of the same song. */
const TAKE_TAG = /\s*[\(\[][^\)\]]*\b(sped up|speed up|slowed|reverb|nightcore|remix|remastered|remaster|version|versions|edit)\b[^\)\]]*[\)\]]|\s+-\s+(sped up|slowed|[^-]*remix|[^-]*version)\s*$/gi;

/** The song behind every take of it: "DOD (Sped Up)" and "DOD" share one key. */
export function baseSongKey(song: string, artist: string): string {
  return `${plainKey(artist)}|${plainKey(song.replace(VERSION_SUFFIX, "").replace(TAKE_TAG, ""))}`;
}

/** True when Apple's top results hold two takes of one song, like "DOD" and "DOD (Sped Up)". */
export function hasSeveralTakes(catalog: CatalogSong[], top = 8): boolean {
  const seen = new Map<string, string>();
  for (const s of catalog.slice(0, top)) {
    const base = baseSongKey(s.trackName, s.artistName), exact = songKey(s);
    const prev = seen.get(base);
    if (prev !== undefined && prev !== exact) return true;
    seen.set(base, exact);
  }
  return false;
}

/**
 * Every take of a song together, the most played first: when a sped-up version has far more views
 * than the original (as on Spotify and Shazam), it leads. Songs keep the place of their best-ranked take.
 */
export function popularFirst<T>(items: T[], key: (item: T) => string, views: (item: T) => number | null | undefined): T[] {
  const groups = new Map<string, T[]>();
  for (const item of items) {
    const k = key(item);
    const g = groups.get(k);
    if (g) g.push(item); else groups.set(k, [item]);
  }
  return [...groups.values()].flatMap((g) =>
    g.map((item, i) => ({ item, i, v: views(item) ?? -1 })).sort((a, b) => b.v - a.v || a.i - b.i).map((x) => x.item)
  );
}

const TAKE_LABEL = /[\(\[]([^\)\]]*\b(?:sped up|speed up|slowed|reverb|nightcore|remix|version|edit)\b[^\)\]]*)[\)\]]|\s+-\s+(sped up|slowed(?: \+ reverb)?|[^-]*remix|[^-]*version)\s*$/i;

/** True for a title that names another take of a song: "DOD (Sped Up)", "Song - Slowed". */
export function isTake(c: Candidate): boolean {
  return TAKE_LABEL.test(c.title.replace(/\s*\|.*$/, ""));
}

/**
 * Another take of a song ("DOD (Sped Up)") posted by the same channel that posted the song's
 * official release ("JT - DOD (Official Audio)" on JTWORLD). Apple often doesn't list these takes,
 * yet they are the artist's own and sometimes the popular one. Shown as "DOD (Sped Up)" by the artist.
 */
export function channelTake(c: Candidate, official: { c: Candidate; o: OfficialScore }[]): OfficialScore | null {
  const label = c.title.replace(/\s*\|.*$/, "").match(TAKE_LABEL);
  if (!label || !isSongLength(c.durationSeconds)) return null;
  const { song } = guessSongArtist(c.title, c.channel);
  const tag = cleanText(label[1] ?? label[2], 40).replace(/\b\w/g, (x) => x.toUpperCase());
  for (const x of official) {
    if (!x.o.release || x.c.channel !== c.channel || x.c.videoId === c.videoId) continue;
    const { song: releaseSong, artist } = x.o.release;
    if (baseSongKey(song, artist) !== baseSongKey(releaseSong, artist)) continue;
    return {
      score: Math.max(MIN_OFFICIAL_SCORE, x.o.score - 5),
      match: null,
      release: { song: `${releaseSong.replace(TAKE_LABEL, "").trim()} (${tag})`, artist },
      reasons: ["Another take on the artist's own channel"],
    };
  }
  return null;
}

/** Apple's songs, one per song (the first album wins), in Apple's order. */
export function uniqueSongs(catalog: CatalogSong[]): CatalogSong[] {
  const seen = new Set<string>();
  return catalog.filter((s) => {
    const k = songKey(s);
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
}

/**
 * The YouTube search to run for what was typed. While someone types an artist ("bil", "billie",
 * "billie e"), Apple's catalog already shows who they mean: most of its top results are by one
 * artist whose name starts with the words typed. Every such prefix then shares one YouTube search
 * (and its cache) under the artist's full name instead of spending one search per keystroke.
 */
export function canonicalQuery(query: string, catalog: CatalogSong[]): string {
  return searchedArtist(query, catalog) ?? query;
}

/**
 * The artist a search is for, when it names only an artist (in full or the start of the name):
 * most of Apple's top results are by one artist whose name starts with the words typed. Null for a
 * song search ("billie eilish bad guy") or when Apple's answer doesn't point at one artist.
 */
export function searchedArtist(query: string, catalog: CatalogSong[]): string | null {
  const q = plainKey(query);
  if (!q) return null;
  const counts = new Map<string, number>();
  for (const s of catalog.slice(0, 10)) {
    const a = plainKey(s.artistName);
    counts.set(a, (counts.get(a) ?? 0) + 1);
  }
  let artist = "", n = 0;
  for (const [a, c] of counts) if (c > n) [artist, n] = [a, c];
  if (n < 3) return null;
  if (artist === q) return artist;
  const words = q.split(" "), names = artist.split(" ");
  const prefix = artist.startsWith(q) ||
    (words.length <= names.length && words.every((w, i) => names[i].startsWith(w)));
  return prefix ? artist : null;
}

/** "3:26" or "1:02:03" → seconds, or null. */
export function parseClock(text: string | undefined | null): number | null {
  if (!text || !/^\d+(:\d{1,2}){1,2}$/.test(text.trim())) return null;
  return text.trim().split(":").reduce((total, part) => total * 60 + Number(part), 0);
}

/**
 * Videos from a youtube.com search answer (the site's own search endpoint, no API key, no daily
 * cap). Only plain videos: no shorts, playlists, channels, ads or live streams.
 */
export function parseSiteSearch(raw: unknown): Candidate[] {
  const sections = (raw as any)?.contents?.twoColumnSearchResultsRenderer?.primaryContents?.sectionListRenderer?.contents;
  if (!Array.isArray(sections)) return [];
  const out: Candidate[] = [];
  for (const section of sections) {
    for (const item of section?.itemSectionRenderer?.contents ?? []) {
      const v = item?.videoRenderer;
      const id = v?.videoId;
      if (typeof id !== "string" || !/^[A-Za-z0-9_-]{11}$/.test(id)) continue;
      const durationSeconds = parseClock(v.lengthText?.simpleText);
      if (durationSeconds === null) continue; // live streams and premieres have no length
      const title = (v.title?.runs ?? []).map((r: any) => r?.text ?? "").join("") || v.title?.simpleText || "";
      const channel = (v.ownerText?.runs ?? []).map((r: any) => r?.text ?? "").join("");
      if (!title || !channel) continue;
      const thumbs = v.thumbnail?.thumbnails;
      const thumb = Array.isArray(thumbs) && thumbs.length ? String(thumbs[thumbs.length - 1]?.url ?? "").split("?")[0] : "";
      const viewText = String(v.viewCountText?.simpleText ?? (v.viewCountText?.runs ?? []).map((r: any) => r?.text ?? "").join(""));
      const viewDigits = viewText.replace(/[^0-9]/g, "");
      const snippet = (v.detailedMetadataSnippets?.[0]?.snippetText?.runs ?? []).map((r: any) => r?.text ?? "").join("");
      out.push({
        videoId: id,
        title: cleanText(title, 140),
        channel: cleanText(channel, 80),
        description: cleanText(snippet, 160),
        thumbnailUrl: thumb || `https://i.ytimg.com/vi/${id}/hqdefault.jpg`,
        durationSeconds,
        publishedAt: null,
        views: viewDigits ? Number(viewDigits) : null,
      });
    }
  }
  return out;
}

/** More words that mark another take of a song, for an artist's song list. */
const OTHER_VERSION = /[\(\[-][^\)\]]*\b(piano|stripped|demo|reprise|a cappella|version|mix|edit)\b/i;

/**
 * An artist's songs, most relevant first: a mix of popularity (Apple's own order for the artist)
 * and how recent the song is. One entry per song; remixes, live takes, sped-up and other versions
 * are left out.
 */
export function artistSongOrder(catalog: CatalogSong[], now = Date.now()): CatalogSong[] {
  const songs = uniqueSongs(catalog.filter((s) => !LIVE_OR_EDIT.test(s.trackName) && !OTHER_VERSION.test(s.trackName)));
  const n = Math.max(1, songs.length);
  return songs
    .map((s, i) => {
      const popular = 1 - i / n;
      const released = s.releaseDate ? Date.parse(s.releaseDate) : NaN;
      const years = Number.isFinite(released) ? Math.max(0, (now - released) / 31_557_600_000) : 10;
      const recent = Math.max(0, 1 - years / 15);
      return { s, score: popular * 0.75 + recent * 0.25, i };
    })
    .sort((a, b) => b.score - a.score || a.i - b.i)
    .map((x) => x.s);
}

/**
 * Puts an artist's songs in order of relevance: all-time popularity (YouTube views, which favour
 * the big hits of any year), today's popularity (Apple's order) and how recent the song is.
 * `appleIndex` is the song's place in Apple's list for the artist.
 */
export function rankArtistSongs<T>(
  items: T[],
  facts: (item: T) => { appleIndex: number; releaseDate?: string | null; views?: number | null },
  now = Date.now(),
): T[] {
  const all = items.map((item, i) => ({ item, i, f: facts(item) }));
  const logs = all.map((x) => (x.f.views && x.f.views > 0 ? Math.log10(x.f.views) : null)).filter((x): x is number => x !== null).sort((a, b) => a - b);
  const top = logs.length ? logs[logs.length - 1] : 1;
  const low = logs.length ? logs[0] : 0;
  const median = logs.length ? logs[Math.floor(logs.length / 2)] : 0;
  const maxIndex = Math.max(1, ...all.map((x) => x.f.appleIndex));
  return all
    .map((x) => {
      const lv = x.f.views && x.f.views > 0 ? Math.log10(x.f.views) : median;
      const viewed = top > low ? (lv - low) / (top - low) : 0.5;
      const popular = 1 - x.f.appleIndex / maxIndex;
      const released = x.f.releaseDate ? Date.parse(x.f.releaseDate) : NaN;
      const years = Number.isFinite(released) ? Math.max(0, (now - released) / 31_557_600_000) : 10;
      const recent = Math.max(0, 1 - years / 15);
      return { ...x, score: viewed * 0.6 + popular * 0.25 + recent * 0.15 };
    })
    .sort((a, b) => b.score - a.score || a.i - b.i)
    .map((x) => x.item);
}

// ---------- Album searches ----------

/** One album from Apple's catalog search. */
export type AlbumHit = { collectionId: number; collectionName: string; artistName: string; trackCount: number };

export function albumHits(raw: unknown): AlbumHit[] {
  const results = (raw as { results?: unknown[] })?.results;
  if (!Array.isArray(results)) return [];
  return results.flatMap((r: any) =>
    typeof r?.collectionId === "number" && typeof r?.collectionName === "string" && typeof r?.artistName === "string"
      ? [{ collectionId: r.collectionId, collectionName: r.collectionName, artistName: r.artistName, trackCount: Number(r.trackCount) || 0 }]
      : []
  );
}

/** "Purpose (Deluxe)", "SOUR - EP" → "purpose", "sour": one key for every edition of an album. */
export function albumKey(name: string): string {
  return plainKey(name.replace(BRACKETS, " ").replace(/\s+-\s+(single|ep)\s*$/i, ""));
}

/**
 * The album a search is for: an album (4 or more songs) among Apple's top album results whose
 * name is what was typed (with or without the artist), or starts with it. Apple's song results
 * for the same search must include the album's songs too (two of them when only the start of the
 * name was typed), so a song search ("peaches") isn't taken for some album that shares its name.
 */
export function searchedAlbum(query: string, albums: AlbumHit[], songs: CatalogSong[]): AlbumHit | null {
  const q = plainKey(query);
  if (q.length < 3) return null;
  for (const a of albums.slice(0, 5)) {
    if (a.trackCount < 4) continue;
    const k = albumKey(a.collectionName), art = plainKey(a.artistName);
    if (!k) continue;
    const named = q === k || q === `${k} ${art}` || q === `${art} ${k}`;
    const prefix = !named && q.length >= 4 && k.startsWith(`${q} `);
    if (!named && !prefix) continue;
    const onAlbum = songs.slice(0, 15).filter((s) => albumKey(s.collectionName) === k && plainKey(s.artistName) === art).length;
    if (onAlbum >= (named ? 1 : 2)) return a;
  }
  return null;
}

/** An album's songs in track order, one per song, without remixes, live takes and other versions. */
export function albumSongOrder(catalog: CatalogSong[]): CatalogSong[] {
  return uniqueSongs(catalog.filter((s) => !LIVE_OR_EDIT.test(s.trackName) && !OTHER_VERSION.test(s.trackName)));
}

/**
 * The album a search is for, read from Apple's song results instead (Apple's album search can miss
 * it: "un verano" finds no "Un Verano Sin Ti", but most of the songs found are from it): three or
 * more of the top ten songs share an album whose name is what was typed or starts with it.
 */
export function albumFromSongs(query: string, songs: CatalogSong[]): { album: string; artist: string } | null {
  const q = plainKey(query);
  if (q.length < 4) return null;
  const groups = new Map<string, { album: string; artists: string[] }>();
  for (const s of songs.slice(0, 10)) {
    const k = albumKey(s.collectionName);
    if (!k || !(k === q || k.startsWith(`${q} `))) continue;
    const g = groups.get(k) ?? { album: s.collectionName.replace(BRACKETS, "").replace(/\s+-\s+(single|ep)\s*$/i, "").trim(), artists: [] };
    g.artists.push(s.artistName.replace(/\s+(&|,|x|feat\.?|with)\s.*$/i, "").trim());
    groups.set(k, g);
  }
  for (const g of groups.values()) {
    if (g.artists.length < 3) continue;
    const counts = new Map<string, number>();
    for (const a of g.artists) counts.set(a, (counts.get(a) ?? 0) + 1);
    const artist = [...counts.entries()].sort((a, b) => b[1] - a[1])[0][0];
    return { album: g.album, artist };
  }
  return null;
}

// ---------- Mood playlists ----------

/** A mood on the Mood screen: its id (what the app sends), name, and the sound the AI aims for. */
export type Mood = { id: string; name: string; sound: string };

export const MOODS: Mood[] = [
  { id: "chill", name: "Chill", sound: "slow, warm and easy: mellow R&B, soft indie, lo-fi-leaning pop, gentle grooves, nothing harsh" },
  { id: "focus", name: "Focus", sound: "steady and unobtrusive for deep work: mostly instrumental or sparse vocals, ambient electronic, post-rock, chillhop, modern classical, no sudden drops" },
  { id: "happy", name: "Happy", sound: "bright, bouncy and feel-good: upbeat pop, funk, disco, soul and sunny indie, big singalong choruses" },
  { id: "heartbreak", name: "Heartbreak", sound: "sad and cathartic for a breakup: ballads, slow R&B, emotional pop and acoustic songs about love lost" },
  { id: "workout", name: "Workout", sound: "fast and loud for training: high-tempo hip-hop, trap, EDM, pop-punk and rock anthems with hard drops and no slow intros" },
  { id: "romance", name: "Romance", sound: "close and slow: love songs, sensual R&B, soul, slow jams and tender ballads" },
  { id: "party", name: "Party", sound: "peak-time party: dance-pop, club hip-hop, reggaeton, house and the biggest bangers people shout along to" },
  { id: "latenight", name: "Late Night", sound: "after midnight in the city: moody R&B, synthwave, dark pop and smooth, low-lit grooves" },
  { id: "roadtrip", name: "Road Trip", sound: "windows-down driving singalongs: classic and modern rock, pop anthems, country crossovers and big choruses" },
  { id: "rainy", name: "Rainy Day", sound: "soft and grey: acoustic, indie folk, jazz-tinged pop, dreamy and reflective songs" },
  { id: "confidence", name: "Confidence", sound: "main-character energy: swaggering hip-hop, empowering pop and strutting anthems" },
  { id: "throwback", name: "Throwback", sound: "nostalgic hits from the 90s and 2000s: pop, R&B, hip-hop and rock everyone grew up on" },
];

export function moodById(id: unknown): Mood | null {
  return MOODS.find((m) => m.id === String(id ?? "")) ?? null;
}

export type MoodSignal = { title: string; artist: string; signal: string };
export type MoodTaste = { loved: { title: string; artist: string }[]; skipped: { title: string; artist: string }[]; heard: { title: string; artist: string }[] };

/**
 * What a listener's plays in a mood say (newest first): songs they liked or listened through are
 * loved, songs they skipped (their latest word on them, and never liked) are skipped, and every
 * song is heard.
 */
export function moodTaste(rows: MoodSignal[], max = 15): MoodTaste {
  const songs = new Map<string, { title: string; artist: string; latest: string; liked: boolean }>();
  for (const r of rows) {
    const key = `${plainKey(r.artist)}|${plainKey(r.title)}`;
    if (!plainKey(r.title)) continue;
    const s = songs.get(key);
    if (s) {
      s.liked ||= r.signal === "liked";
    } else {
      songs.set(key, { title: r.title, artist: r.artist, latest: r.signal, liked: r.signal === "liked" });
    }
  }
  const all = [...songs.values()];
  const pick = (s: { title: string; artist: string }) => ({ title: s.title, artist: s.artist });
  return {
    loved: all.filter((s) => s.liked || s.latest === "played").slice(0, max).map(pick),
    skipped: all.filter((s) => !s.liked && s.latest === "skipped").slice(0, max).map(pick),
    heard: all.slice(0, 40).map(pick),
  };
}

/** Leaves out songs the listener skipped in this mood. */
export function withoutSkipped<T extends { title: string; artist: string }>(songs: T[], skipped: { title: string; artist: string }[]): T[] {
  const no = new Set(skipped.map((s) => `${plainKey(s.artist)}|${plainKey(s.title)}`));
  return songs.filter((s) => !no.has(`${plainKey(s.artist)}|${plainKey(s.title)}`));
}

// ---------- Learning from AI playlists ----------

/**
 * The feedback bucket for songs played from AI playlists of new songs ("Your Mix", a typed mood,
 * "Inspired by"). It lives in mood_feedback beside the Mood screen's moods, which never use this id.
 */
export const MIX_FEEDBACK = "mix";

/**
 * Lead artists the listener keeps skipping: at least `min` of their songs skipped, and none of
 * their songs played through or liked. Their songs stay out of new playlists.
 */
export function skippedArtists(taste: MoodTaste, min = 2): string[] {
  const key = (artist: string) => leadArtistKey(artist) || plainKey(artist);
  const kept = new Set(taste.loved.map((s) => key(s.artist)));
  const counts = new Map<string, { name: string; n: number }>();
  for (const s of taste.skipped) {
    const k = key(s.artist);
    if (!k || kept.has(k)) continue;
    const c = counts.get(k) ?? { name: s.artist, n: 0 };
    c.n++;
    counts.set(k, c);
  }
  return [...counts.values()].filter((c) => c.n >= min).map((c) => c.name);
}

/** True when the song is by one of these artists (by lead artist). */
export function byArtist(song: { artist: string }, artists: string[]): boolean {
  const key = (artist: string) => leadArtistKey(artist) || plainKey(artist);
  const no = new Set(artists.map(key));
  return no.has(key(song.artist));
}

export const MOOD_PROMPT = `You are a music curator who builds the perfect playlist for one mood, for one listener.

You get the mood, the sound it calls for, and what this listener did with earlier picks for this mood:
- loved: songs they listened through or liked here. They show the listener's taste in this mood (genres, eras, language, energy). Lean the whole playlist towards them: more songs like these, by those artists and their peers. You may include up to 3 loved songs again.
- skipped: songs they skipped here. Never include them, and avoid songs that sound close to them.
- heard: songs they already got for this mood. Apart from the loved ones above, pick songs not on this list.
With no loved songs yet, pick the strongest, most popular fits for the mood.

First write the brief: one sentence on the sound you are going for (genres, era, tempo, energy, peers), shaped by the loved songs when there are any.

Then follow your brief exactly and pick 20 songs:
- Real, released songs only, with their official title and the main credited artist as streaming services list them. Never invent a song.
- Studio versions: no live (en vivo), remix, sped up, cover or karaoke versions.
- At most two songs by any one artist.
- Mostly well-known songs that fit the mood perfectly, plus a few deeper cuts with the same feel.
- Order them so the playlist flows, the strongest fits first.
Also give the playlist a short, evocative name (2-4 words, no quotes, not just the mood's name).`;

// ---------- Auto playlist from the listener's likes ----------

/** A liked track as the AI sees it: its clean song and artist (raw YouTube titles are tidied). */
export function likedSong(title: string, channel: string): { title: string; artist: string } {
  const { song, artist } = guessSongArtist(title, channel);
  return { title: cleanText(song || title, 100), artist: cleanText(artist || channel, 80) };
}

/**
 * The AI's picks from the listener's liked songs (by their number in the list it was given), in the
 * AI's order: unknown numbers and repeats dropped, and only one song per (lead) artist.
 */
export function pickFromLikes<T extends { title: string; artist: string }>(raw: unknown, likes: T[], max: number): T[] {
  const picks = (raw as { picks?: unknown })?.picks;
  const seen = new Set<number>();
  const artists = new Set<string>();
  const out: T[] = [];
  for (const p of Array.isArray(picks) ? picks : []) {
    const i = Number(p);
    if (!Number.isInteger(i) || i < 0 || i >= likes.length || seen.has(i)) continue;
    seen.add(i);
    const artist = leadArtistKey(likes[i].artist) || plainKey(likes[i].artist);
    if (artists.has(artist)) continue;
    artists.add(artist);
    out.push(likes[i]);
    if (out.length >= max) break;
  }
  return out;
}

/** The AI's answer when it picks from the listener's likes: a brief, a name, and the songs' numbers. */
export const PICKS_SCHEMA = {
  name: "picks_from_likes",
  strict: true,
  schema: {
    type: "object",
    additionalProperties: false,
    required: ["brief", "name", "picks"],
    properties: {
      brief: { type: "string" },
      name: { type: "string" },
      picks: { type: "array", items: { type: "integer" } },
    },
  },
};

/** What the AI is told about earlier AI playlists, for both kinds of playlist of new songs. */
const HEARD_RULES = `
You may also get what the listener did with songs from earlier AI playlists:
- loved: songs they listened through or liked. Their strongest taste signal: favour songs like these, by those artists and their peers, when they fit the mood. Never pick these songs again.
- skipped: songs they skipped within seconds. Never pick them, and avoid songs that sound close to them.
- skippedArtists: artists they keep skipping. Never pick a song by them.
- recent: songs already in their recent AI playlists. Never pick these again: every playlist brings new songs.`;

export const LIKES_PROMPT = `You are a music curator. You get the songs a listener liked. Build them a playlist of NEW songs for ONE mood they clearly love: real, released songs that are NOT on their liked list.

First choose the mood. Likes are often a mix of very different things (club, gospel, rock, slow R&B). Do NOT blend them. Find the single strongest mood a large group of their likes share, such as "late-night R&B", "Latin party" or "chill acoustic", and build only that. If "avoid" lists the briefs of their last mixes, choose a mood clearly different from each of them.
Write the brief: one sentence naming that mood and its sound (tempo, energy, genres).
Then pick 30 songs:
- Every song fits that one mood: same energy and feel from first to last. A song that would break the mood is left out, however close it is to their taste.
- Never a song from the liked list, and never another version of one (live, remix, sped up, acoustic).
- Real, released studio songs with their official title and main credited artist as streaming services list them. Never invent a song.
- Exactly one song per artist. Mostly artists the listener hasn't liked yet, plus a few lesser-known songs by artists they already like.
- Order them so the playlist flows, the strongest fits first.
Also give the playlist a short, evocative name for that mood (2-4 words, no quotes).
${HEARD_RULES}`;

export const TYPED_MOOD_PROMPT = `You are a music curator. A listener typed a mood, scene or vibe. You also get the songs they liked. Build them a playlist of NEW songs for exactly that mood.

The mood comes first. Every song must clearly fit it: its tempo, energy and feel. Their likes only decide WHICH fitting songs you pick (genres, languages, eras they enjoy); they never pull in a song that doesn't fit. For "dancing at the club", every song is an upbeat club track, never a slow jam, even if they like slow jams. If their likes have no songs near the mood, ignore their likes and pick the strongest fits for the mood.
First write the brief: one sentence on the sound: the mood's tempo and energy, in the genres of their likes that fit it.
Then pick 30 songs:
- Every song fits the mood. When unsure, leave it out.
- Exactly one song per artist: 30 different artists. Never two songs by the same artist, including features.
- Real, released studio songs with their official title and main credited artist as streaming services list them. Never invent a song.
- Mostly artists the listener hasn't liked yet, plus a few lesser-known songs by artists they already like.
- Never a song from the liked list, and never another version of one (live, remix, sped up, acoustic).
- Order them so the playlist flows, the strongest fits first.
Also give the playlist a short, evocative name (2-4 words, no quotes).
${HEARD_RULES}`;

/** Songs the listener liked, by song and lead artist, to keep them out of a "new songs" playlist. */
export function likedKeys(likes: { title: string; artist: string }[]): Set<string> {
  return new Set(likes.map((l) => `${leadArtistKey(l.artist) || plainKey(l.artist)}|${plainWords(l.title.replace(TAKE_TAG, "")).join(" ")}`));
}

/** True when the song is one of the listener's likes (any take of it). */
export function isLiked(song: { title: string; artist: string }, keys: Set<string>): boolean {
  return keys.has(`${leadArtistKey(song.artist) || plainKey(song.artist)}|${plainWords(song.title.replace(TAKE_TAG, "")).join(" ")}`);
}

export const MOOD_LIKES_PROMPT = `You build a playlist for one mood using ONLY the songs the listener liked.

You get the mood, the sound it calls for, the listener's liked songs numbered from 0, and what they did with earlier picks for this mood:
- loved: songs they listened through or liked in this mood. Pick these again when they fit, and favour songs like them.
- skipped: songs they skipped in this mood. Never pick them.
Pick from the liked list and nothing else: never add a song that isn't on it.
- Only songs that really fit the mood. Fewer songs that fit beat more that don't; never fewer than 5 when the list has 5 artists.
- Exactly one song per artist.
- At most 20 songs, the strongest fits first, ordered so the playlist flows.
Return their numbers in that order as picks, a one-sentence brief on the sound, and a short, evocative name (2-4 words, no quotes, not just the mood's name).`;
