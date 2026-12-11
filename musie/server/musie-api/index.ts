// musie-api: the server side of the Musie iOS app. Keeps the OpenAI and YouTube Data API keys off
// the phone, turns a mood into scored YouTube music picks, and stores playlists, history, likes and
// scorecards in the `musie` schema.
//
// Secrets (Supabase Edge Function secrets): OPENAI_API_KEY, YOUTUBE_API_KEY.
// Optional: OPENAI_MODEL (default gpt-5-mini), OPENAI_REASONING_EFFORT (default low; "none" to omit).
// SUPABASE_DB_URL is provided by the Supabase runtime.
//
// Every request except /health and /register carries the device token from /register in
// the X-Musie-Token header. Deployed with verify_jwt = false because of that.
import postgres from "npm:postgres@3.4.5";
import {
  bigArtwork,
  catalogMatch,
  labelRelease,
  keepVerified,
  INSPIRED_PROMPT,
  INSPIRED_SCHEMA,
  type InspiredPlaylist,
  likedSong,
  pickFromLikes,
  PICKS_SCHEMA,
  LIKES_PROMPT,
  TYPED_MOOD_PROMPT,
  leadArtistKey,
  likedKeys,
  isLiked,
  MOOD_LIKES_PROMPT,
  overlap,
  sanitizeInspired,
  type Candidate,
  cacheKey,
  parseSiteSearch,
  searchedArtist,
  artistSongOrder,
  rankArtistSongs,
  baseSongKey,
  type Mood,
  moodById,
  moodTaste,
  type MoodSignal,
  MIX_FEEDBACK,
  skippedArtists,
  byArtist,
  MOOD_PROMPT,
  withoutSkipped,
  channelTake,
  isTake,
  hasSeveralTakes,
  popularFirst,
  albumHits,
  type AlbumHit,
  albumSongOrder,
  searchedAlbum,
  albumFromSongs,
  albumKey,
  plainKey,
  songKey,
  uniqueSongs,
  type CatalogSong,
  catalogSongs,
  guessSongArtist,
  MIN_OFFICIAL_SCORE,
  officialScore,
  type OfficialScore,
  cleanText,
  decodeEntities,
  HttpError,
  mergeCandidates,
  MIN_SONG_SCORE,
  fallbackSongs,
  moodFromLikes,
  parseIsoDuration,
  PLAN_PROMPT,
  PLAN_SCHEMA,
  RateLimiter,
  sanitizePlan,
  sanitizeScores,
  SCORE_PROMPT,
  SCORE_SCHEMA,
  type Score,
  scoreSong,
  type SearchPlan,
} from "./logic.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL") ?? "", { prepare: false, max: 3, idle_timeout: 20 });
const aiLimiter = new RateLimiter(40, 3_600_000);
const registerLimiter = new RateLimiter(20, 3_600_000);
const inspiredLimiter = new RateLimiter(60, 3_600_000);
const feedbackLimiter = new RateLimiter(600, 3_600_000);

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

async function sha256(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function randomToken(): string {
  const buf = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...buf)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

async function authenticate(req: Request): Promise<string> {
  const token = req.headers.get("x-musie-token") ?? "";
  if (token.length < 20) throw new HttpError(401, "Missing device token");
  const rows = await sql`update musie.devices set last_seen_at = now() where token_hash = ${await sha256(token)} returning id`;
  if (rows.length === 0) throw new HttpError(401, "Unknown device. Please reopen the app.");
  return rows[0].id as string;
}

// ---------- OpenAI ----------

async function openai(system: string, user: unknown, schema: Record<string, unknown>): Promise<unknown> {
  const key = Deno.env.get("OPENAI_API_KEY");
  if (!key) throw new HttpError(503, "Mood search is not configured on the server yet (missing OpenAI key).");
  const effort = Deno.env.get("OPENAI_REASONING_EFFORT") ?? "low";
  const request: Record<string, unknown> = {
    model: Deno.env.get("OPENAI_MODEL") ?? "gpt-5-mini",
    messages: [
      { role: "system", content: system },
      { role: "user", content: JSON.stringify(user) },
    ],
    response_format: { type: "json_schema", json_schema: schema },
    max_completion_tokens: 6000,
  };
  if (effort !== "none") request.reasoning_effort = effort;
  const res = await fetch("https://api.openai.com/v1/chat/completions", {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${key}` },
    body: JSON.stringify(request),
    signal: AbortSignal.timeout(40_000),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    console.error("openai error", res.status, data?.error?.message);
    throw new HttpError(502, "The AI service is unavailable right now.");
  }
  try {
    return JSON.parse(String(data?.choices?.[0]?.message?.content ?? ""));
  } catch {
    throw new HttpError(502, "The AI reply was not readable.");
  }
}

// ---------- YouTube Data API v3 ----------

async function youtube(path: string, params: Record<string, string>): Promise<Record<string, unknown>> {
  const key = Deno.env.get("YOUTUBE_API_KEY");
  if (!key) throw new HttpError(503, "YouTube search is not configured on the server yet (missing YouTube key).");
  const url = new URL(`https://www.googleapis.com/youtube/v3/${path}`);
  for (const [k, v] of Object.entries(params)) url.searchParams.set(k, v);
  url.searchParams.set("key", key);
  const res = await fetch(url, { signal: AbortSignal.timeout(15_000) });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const reason = data?.error?.errors?.[0]?.reason ?? "";
    console.error("youtube error", res.status, reason, data?.error?.message);
    // Google reports the daily search cap as quotaExceeded (units) or rateLimitExceeded ("Search
    // Queries per day"); both last until the daily reset at midnight Pacific.
    if (["quotaExceeded", "rateLimitExceeded", "dailyLimitExceeded"].includes(reason)) throw new HttpError(429, "Musie used up today's YouTube search quota. Try again tomorrow.");
    throw new HttpError(502, "YouTube search failed.");
  }
  return data;
}

/**
 * A search on youtube.com itself, the way the website does it (its own search endpoint, no API
 * key, no daily quota). Personal app only: this is not the public API. Returns [] on any failure
 * so the caller can fall back to the Data API.
 */
async function siteSearch(query: string): Promise<Candidate[]> {
  try {
    const res = await fetch("https://www.youtube.com/youtubei/v1/search?prettyPrint=false", {
      method: "POST",
      headers: { "Content-Type": "application/json", "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15" },
      body: JSON.stringify({
        context: { client: { clientName: "WEB", clientVersion: "2.20241201.00.00", hl: "en", gl: "US" } },
        query,
        params: "EgIQAQ==", // videos only
      }),
      signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) {
      console.error("site search error", res.status);
      return [];
    }
    return parseSiteSearch(await res.json()).slice(0, 20);
  } catch (e) {
    console.error("site search failed", String(e));
    return [];
  }
}

/**
 * One YouTube query → music videos with durations, from youtube.com's own search (no quota), or
 * the Data API when that fails. Cached for 30 days: which videos match a song barely changes.
 */
async function searchYouTube(query: string): Promise<Candidate[]> {
  const key = cacheKey(query);
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '30 days'`;
  if (cached.length > 0) return cached[0].payload as Candidate[];

  // youtube.com's own search first: no key and no daily cap. The Data API is the backup.
  const site = await siteSearch(query);
  if (site.length > 0) {
    await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(site)})
              on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
    return site;
  }

  const search = await youtube("search", {
    part: "snippet",
    q: query,
    type: "video",
    videoCategoryId: "10", // Music
    videoEmbeddable: "true",
    videoSyndicated: "true",
    safeSearch: "moderate",
    maxResults: "15",
  });
  const items = (search.items as Array<Record<string, any>> | undefined) ?? [];
  const ids = items.map((i) => i.id?.videoId).filter((id): id is string => typeof id === "string");
  if (ids.length === 0) return [];
  const details = await youtube("videos", { part: "snippet,contentDetails,status", id: ids.join(",") });
  const byId = new Map<string, Record<string, any>>();
  for (const v of (details.items as Array<Record<string, any>> | undefined) ?? []) byId.set(v.id, v);

  const candidates: Candidate[] = [];
  for (const id of ids) {
    const v = byId.get(id);
    if (!v || v.status?.embeddable === false) continue;
    const sn = v.snippet ?? {};
    candidates.push({
      videoId: id,
      title: decodeEntities(cleanText(sn.title, 140)),
      channel: decodeEntities(cleanText(sn.channelTitle, 80)),
      description: cleanText(sn.description, 160),
      thumbnailUrl: sn.thumbnails?.high?.url ?? sn.thumbnails?.medium?.url ?? sn.thumbnails?.default?.url ?? null,
      durationSeconds: parseIsoDuration(v.contentDetails?.duration),
      publishedAt: sn.publishedAt ?? null,
    });
  }
  await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(candidates)})
            on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
  return candidates;
}

type Pick = { track: TrackDTO; scorecard: ScorecardDTO };
type TrackDTO = { videoId: string; title: string; channel: string; thumbnailUrl: string | null; durationSeconds: number | null };
type ScorecardDTO = { id: string; videoId: string; query: string; score: number; reasons: string[]; tags: string[]; createdAt: string };

function trackDTO(r: Record<string, any>): TrackDTO {
  return { videoId: r.video_id, title: r.title, channel: r.channel, thumbnailUrl: r.thumbnail_url, durationSeconds: r.duration_seconds };
}

function scorecardDTO(r: Record<string, any>): ScorecardDTO {
  return { id: r.id, videoId: r.video_id, query: r.query, score: r.score, reasons: r.reasons, tags: r.mood_tags, createdAt: new Date(r.created_at).toISOString() };
}

async function saveTracks(candidates: Candidate[]) {
  for (const c of candidates) {
    await sql`insert into musie.tracks (video_id, title, channel, thumbnail_url, duration_seconds, published_at)
              values (${c.videoId}, ${c.title}, ${c.channel}, ${c.thumbnailUrl}, ${c.durationSeconds}, ${c.publishedAt})
              on conflict (video_id) do update set title = excluded.title, channel = excluded.channel,
                thumbnail_url = excluded.thumbnail_url, duration_seconds = excluded.duration_seconds, updated_at = now()`;
  }
}

/** The core flow: mood → AI search plan → YouTube → AI relevance scores → stored scorecards. */
async function moodSearch(deviceId: string, mood: string, exclude: string[], round: number): Promise<{ plan: SearchPlan; picks: Pick[] }> {
  if (!aiLimiter.allow(deviceId)) throw new HttpError(429, "That's a lot of searching. Take a breather and try again in a bit.");
  const plan = sanitizePlan(
    await openai(PLAN_PROMPT, round > 0 ? { mood, note: `Round ${round + 1}: suggest different artists than an earlier round.` } : { mood }, PLAN_SCHEMA),
    mood,
  );
  const lists = await Promise.all(plan.queries.map((q) => searchYouTube(q)));
  const candidates = mergeCandidates(lists, new Set(exclude), 24);
  if (candidates.length === 0) return { plan, picks: [] };

  const raw = await openai(
    SCORE_PROMPT,
    {
      request: mood,
      intendedSound: plan.interpretation,
      videos: candidates.map((c) => ({ videoId: c.videoId, title: c.title, channel: c.channel, minutes: c.durationSeconds ? Math.round(c.durationSeconds / 6) / 10 : null, description: c.description })),
    },
    SCORE_SCHEMA,
  );
  const scores: Score[] = sanitizeScores(raw, candidates);
  await saveTracks(candidates);
  const byId = new Map(candidates.map((c) => [c.videoId, c]));

  const picks: Pick[] = [];
  for (const s of scores) {
    const c = byId.get(s.videoId)!;
    const [row] = await sql`insert into musie.scorecards (device_id, query, video_id, score, reasons, mood_tags)
                            values (${deviceId}, ${mood}, ${s.videoId}, ${s.score}, ${s.reasons}, ${s.tags.length ? s.tags : plan.moodTags})
                            returning *`;
    picks.push({
      track: { videoId: c.videoId, title: c.title, channel: c.channel, thumbnailUrl: c.thumbnailUrl, durationSeconds: c.durationSeconds },
      scorecard: scorecardDTO(row),
    });
  }
  return { plan, picks };
}

// ---------- Song search and trending ----------

/** Apple's iTunes catalog (no key needed). Answers are cached for a week; failures are not cached. */
async function itunes(term: string, limit: number, country = "US", titlesOnly = false): Promise<CatalogSong[]> {
  const clean = term.toLowerCase().replace(/\s+/g, " ").trim().slice(0, 120);
  if (!clean) return [];
  const key = `itunes:${country === "US" ? "" : `${country}:`}${titlesOnly ? "title:" : ""}${limit}:${clean}`;
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '7 days'`;
  if (cached.length > 0) return cached[0].payload as CatalogSong[];
  const url = new URL("https://itunes.apple.com/search");
  url.searchParams.set("term", clean);
  url.searchParams.set("entity", "song");
  url.searchParams.set("limit", String(limit));
  url.searchParams.set("country", country);
  if (titlesOnly) url.searchParams.set("attribute", "songTerm");
  try {
    // Apple's search sometimes refuses or stalls for a moment: one more try before giving up.
    let res: Response | null = null;
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        res = await fetch(url, { signal: AbortSignal.timeout(attempt === 0 ? 6_000 : 8_000) });
        if (res.ok) break;
        console.error("itunes error", res.status);
      } catch (e) {
        console.error("itunes attempt failed", String(e));
        res = null;
      }
      if (attempt === 0) await new Promise((r) => setTimeout(r, 400));
    }
    if (!res?.ok) return [];
    const songs = catalogSongs(await res.json());
    await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(songs)})
              on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
    return songs;
  } catch (e) {
    console.error("itunes failed", String(e));
    return [];
  }
}

/**
 * Official videos Musie already found, by songKey: tracks saved under Apple's song and artist
 * names (search, trending and Inspired results all are). Costs no YouTube search.
 */
async function knownVideos(songs: { trackName: string; artistName: string }[]): Promise<Map<string, Candidate>> {
  const out = new Map<string, Candidate>();
  if (songs.length === 0) return out;
  const wanted = new Set(songs.map(songKey));
  const titles = [...new Set(songs.map((s) => s.trackName.toLowerCase()))];
  const rows = await sql`select * from musie.tracks where lower(title) in ${sql(titles)} order by updated_at desc`;
  for (const r of rows) {
    const k = songKey({ trackName: r.title, artistName: r.channel });
    if (!wanted.has(k) || out.has(k)) continue;
    out.set(k, {
      videoId: r.video_id, title: r.title, channel: r.channel, description: "", thumbnailUrl: r.thumbnail_url,
      durationSeconds: r.duration_seconds, publishedAt: r.published_at ? new Date(r.published_at).toISOString() : null,
    });
  }
  return out;
}

/** A video shown under its release's name: Apple's title, artist and cover, YouTube's video. */
function asRelease(c: Candidate, o: OfficialScore): Candidate {
  if (!o.release) return c;
  return {
    ...c,
    title: cleanText(o.release.song, 140),
    channel: cleanText(o.release.artist, 80),
    thumbnailUrl: bigArtwork(o.match?.artworkUrl100 ?? null) ?? c.thumbnailUrl,
  };
}

/**
 * A plain song search that only ever shows official music: each YouTube result must be a song in
 * Apple's catalog (title and artist) or an official upload (Topic, VEVO, the artist's own channel),
 * must score as an official release, and is shown under a clean title and artist (Apple's cover
 * when there is one). One video per song, in YouTube's order.
 */
async function songSearch(typed: string, token: string): Promise<Pick[]> {
  const now = new Date().toISOString();
  const typedCatalog = await itunes(typed, 25);
  // Free first: when Musie already knows the official video of Apple's top songs for this search,
  // answer from those without a YouTube search.
  const artist = searchedArtist(typed, typedCatalog);
  // Just an album ("sour", "un verano", "justice justin bieber"): all of its songs.
  if (!artist) {
    let album = searchedAlbum(typed, await itunesAlbums(typed), typedCatalog);
    const guess = album ? null : albumFromSongs(typed, typedCatalog);
    if (guess) {
      // That album's id, from Apple's songs for its name and artist (Apple's album search can't
      // find every album, even by its full name).
      const k = albumKey(guess.album);
      const onIt = (await itunes(`${guess.artist} ${guess.album}`, 25)).filter((s) => s.collectionId && albumKey(s.collectionName) === k);
      // The edition with the most of these songs (the full album, not a single).
      const counts = new Map<number, number>();
      for (const s of onIt) counts.set(s.collectionId!, (counts.get(s.collectionId!) ?? 0) + 1);
      const id = [...counts.entries()].sort((a, b) => b[1] - a[1])[0]?.[0];
      if (id) album = { collectionId: id, collectionName: guess.album, artistName: guess.artist, trackCount: 0 };
    }
    if (album) {
      const all = await listSearch({ kind: "album", id: String(album.collectionId) }, typed, token);
      if (all.length > 0) return all;
    }
  }
  const songs = uniqueSongs(typedCatalog).slice(0, 12);
  const known = await knownVideos(songs);
  const top = songs.slice(0, 6);
  // (Not for an artist: their known songs are only a few of their hits.)
  // (Nor when the search holds two takes of a song, like "DOD" and "DOD (Sped Up)": saved videos
  // carry no view counts, and the most played take should lead.)
  if (!artist && !hasSeveralTakes(typedCatalog) && top.length >= 3 && known.has(songKey(top[0])) && top.filter((s) => known.has(songKey(s))).length >= Math.min(4, top.length)) {
    const hits = songs.flatMap((s) => known.get(songKey(s)) ?? []);
    return hits.map((c) => ({
      track: { videoId: c.videoId, title: c.title, channel: c.channel, thumbnailUrl: c.thumbnailUrl, durationSeconds: c.durationSeconds },
      scorecard: { id: `rel:${c.videoId}`, videoId: c.videoId, query: typed, score: 90, reasons: ["Song in Apple's catalog", "Official video Musie found before"], tags: ["official"], createdAt: now },
    }));
  }
  // Just an artist ("justin bieber", or the start of the name): all of their songs.
  if (artist) {
    const all = await listSearch({ kind: "artist", id: artist }, typed, token);
    if (all.length > 0) return all;
  }
  const query = typed;
  const [candidates, catalog] = [await searchYouTube(query), typedCatalog];
  const relevant = candidates.map((c, rank) => ({ c, rank })).filter((x) => scoreSong(query, x.c, x.rank).score >= MIN_SONG_SCORE);
  // First against Apple's results for the search itself; videos not found there (an artist's older
  // hits, say) are looked up one by one, a few at a time, cached.
  const scored = relevant.map((x) => ({ ...x, o: officialScore(x.c, catalog) }));
  const misses = scored.filter((x) => !x.o.match).slice(0, 8); // Apple's cover and name are preferred
  await mapLimited(misses, 4, async (x) => {
    const { song, artist } = guessSongArtist(x.c.title, x.c.channel);
    x.o = officialScore(x.c, await itunes(`${artist} ${song}`, 25));
  });
  // Other takes of a found song on the same official channel ("DOD (Sped Up)"), which Apple may
  // not list: the official release already shows they are what was searched for.
  const official = scored.filter((x) => x.o.release && x.o.score >= MIN_OFFICIAL_SCORE);
  const shown = new Set(official.map((x) => x.c.videoId));
  // A search for the take itself ("dod sped up") can leave out the channel's official release:
  // look that one up too, only to vouch for the take (it isn't shown).
  const takeChannels = new Set(candidates.filter((c) => !shown.has(c.videoId) && isTake(c)).map((c) => c.channel));
  const siblings = candidates.filter((c) => takeChannels.has(c.channel) && !shown.has(c.videoId) && !isTake(c)).slice(0, 3);
  const vouchers = [...official];
  await mapLimited(siblings, 3, async (c) => {
    const { song, artist } = guessSongArtist(c.title, c.channel);
    const o = officialScore(c, await itunes(`${artist} ${song}`, 25));
    if (o.release && o.score >= MIN_OFFICIAL_SCORE) vouchers.push({ c, rank: 0, o });
  });
  candidates.forEach((c, rank) => {
    if (shown.has(c.videoId)) return;
    const o = channelTake(c, vouchers);
    if (o) scored.push({ c, rank, o });
  });
  const best = new Map<string, { c: Candidate; o: OfficialScore; order: number }>();
  for (const { c, rank, o } of scored) {
    if (!o.release || o.score < MIN_OFFICIAL_SCORE) continue;
    const key = `${o.release.song}|${o.release.artist}`.toLowerCase();
    const prev = best.get(key);
    if (!prev || o.score > prev.o.score) best.set(key, { c, o, order: prev ? Math.min(prev.order, rank) : rank });
  }
  const kept = popularFirst(
    [...best.values()].sort((a, b) => a.order - b.order),
    (k) => baseSongKey(k.o.release!.song, k.o.release!.artist),
    (k) => k.c.views,
  ).slice(0, 12);

  // Nothing confirmed as an official release (Apple didn't answer, say): never come back empty,
  // show the best matches YouTube found, named from their titles.
  if (kept.length === 0) {
    const fallback = fallbackSongs(query, candidates).map(({ c, score, reasons }) => {
      const { song, artist } = guessSongArtist(c.title, c.channel);
      return { c: { ...c, title: cleanText(song || c.title, 140), channel: cleanText(artist || c.channel, 80) }, score, reasons };
    });
    await saveTracks(fallback.map((f) => f.c));
    return fallback.map(({ c, score, reasons }) => ({
      track: { videoId: c.videoId, title: c.title, channel: c.channel, thumbnailUrl: c.thumbnailUrl, durationSeconds: c.durationSeconds },
      scorecard: { id: `rel:${c.videoId}`, videoId: c.videoId, query: typed, score, reasons, tags: [], createdAt: now },
    }));
  }

  const releases = kept.map((k) => ({ c: asRelease(k.c, k.o), o: k.o }));
  await saveTracks(releases.map((r) => r.c));
  return releases.map(({ c, o }) => ({
    track: { videoId: c.videoId, title: c.title, channel: c.channel, thumbnailUrl: c.thumbnailUrl, durationSeconds: c.durationSeconds },
    // Not stored: one search can run on every pause in typing. The id is not a UUID, so history
    // and playlists simply record the song without this scorecard.
    scorecard: { id: `rel:${c.videoId}`, videoId: c.videoId, query: typed, score: o.score, reasons: o.reasons, tags: ["official"], createdAt: now },
  }));
}

/** Every song Apple lists for an artist (up to 200, most popular first). Cached a week. */
async function artistCatalog(artist: string): Promise<CatalogSong[]> {
  const key = `itunes:artist:v1:${artist}`;
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '7 days'`;
  if (cached.length > 0) return cached[0].payload as CatalogSong[];
  try {
    const find = new URL("https://itunes.apple.com/search");
    find.searchParams.set("term", artist);
    find.searchParams.set("entity", "musicArtist");
    find.searchParams.set("limit", "5");
    const found = ((await (await fetch(find, { signal: AbortSignal.timeout(8_000) })).json())?.results ?? []) as Array<Record<string, any>>;
    const match = found.find((a) => plainKey(String(a.artistName ?? "")) === artist) ?? found[0];
    if (!match?.artistId) return [];
    const lookup = new URL("https://itunes.apple.com/lookup");
    lookup.searchParams.set("id", String(match.artistId));
    lookup.searchParams.set("entity", "song");
    lookup.searchParams.set("limit", "200");
    const songs = catalogSongs(await (await fetch(lookup, { signal: AbortSignal.timeout(10_000) })).json());
    if (songs.length > 0) {
      await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(songs)})
                on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
    }
    return songs;
  } catch (e) {
    console.error("artist catalog failed", String(e));
    return [];
  }
}

/** Apple's top albums for a search (cached a week). */
async function itunesAlbums(term: string): Promise<AlbumHit[]> {
  const clean = term.toLowerCase().replace(/\s+/g, " ").trim().slice(0, 120);
  const key = `itunes:albums:v1:${clean}`;
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '7 days'`;
  if (cached.length > 0) return cached[0].payload as AlbumHit[];
  try {
    const url = new URL("https://itunes.apple.com/search");
    url.searchParams.set("term", clean);
    url.searchParams.set("entity", "album");
    url.searchParams.set("limit", "5");
    url.searchParams.set("country", "US");
    const res = await fetch(url, { signal: AbortSignal.timeout(8_000) });
    if (!res.ok) return [];
    const albums = albumHits(await res.json());
    await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(albums)})
              on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
    return albums;
  } catch (e) {
    console.error("itunes albums failed", String(e));
    return [];
  }
}

/** An album's songs from Apple, in track order. Cached a week. */
async function albumCatalog(collectionId: string): Promise<CatalogSong[]> {
  if (!/^\d{1,15}$/.test(collectionId)) return [];
  const key = `itunes:album:v1:${collectionId}`;
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '7 days'`;
  if (cached.length > 0) return cached[0].payload as CatalogSong[];
  try {
    const lookup = new URL("https://itunes.apple.com/lookup");
    lookup.searchParams.set("id", collectionId);
    lookup.searchParams.set("entity", "song");
    lookup.searchParams.set("limit", "200");
    const songs = catalogSongs(await (await fetch(lookup, { signal: AbortSignal.timeout(10_000) })).json());
    if (songs.length > 0) {
      await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(songs)})
                on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
    }
    return songs;
  } catch (e) {
    console.error("album catalog failed", String(e));
    return [];
  }
}

/** What a song list is for: all of an artist's songs, or all of an album's. */
type ListSource = { kind: "artist" | "album"; id: string };

function sourceCatalog(src: ListSource): Promise<CatalogSong[]> {
  return src.kind === "album" ? albumCatalog(src.id) : artistCatalog(src.id);
}

type ArtistEntry = { song: CatalogSong; c: Candidate };

/** A song of the artist's list as shown: Apple's title, artist and cover, YouTube's video. */
function artistTrack({ song, c }: ArtistEntry): Candidate {
  return { ...c, title: cleanText(song.trackName, 140), channel: cleanText(song.artistName, 80), thumbnailUrl: bigArtwork(song.artworkUrl100) ?? c.thumbnailUrl };
}
type ArtistBuild = { found: Map<number, ArtistEntry>; ranked: () => ArtistEntry[]; done: Promise<ArtistEntry[]> };
const artistBuilds = new Map<string, ArtistBuild>();

/**
 * All of an artist's songs, or all of an album's, that have an official video, most relevant first (all-time views,
 * today's popularity and release date; see rankArtistSongs). Each song is matched to its video once (cached a month), the whole list is
 * cached a week. The first time, the answer comes back after about 8 seconds with the songs matched
 * so far, and the rest are matched in the background for the next search.
 */
async function listSearch(src: ListSource, typed: string, token: string): Promise<Pick[]> {
  const key = `${src.kind}:v2:${src.id}`;
  const artist = `${src.kind}:${src.id}`; // the in-flight build's name
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '7 days'`;
  let entries: ArtistEntry[];
  if (cached.length > 0) {
    entries = cached[0].payload as ArtistEntry[];
  } else {
    let state = artistBuilds.get(artist);
    if (!state) {
      const found = new Map<number, ArtistEntry>();
      const st: ArtistBuild = { found, ranked: () => [], done: Promise.resolve([]) };
      st.done = (async () => {
       try {
        const catalog = await sourceCatalog(src);
        // An artist's songs by popularity and age; an album's in track order (the ranking below
        // then puts its most played songs first).
        const order = src.kind === "album" ? albumSongOrder(catalog) : artistSongOrder(catalog);
        const appleIndex = new Map(catalog.map((s, i) => [songKey(s), i] as [string, number]).reverse());
        // Each video once, then in order of relevance.
        st.ranked = () => {
          const seen = new Set<string>();
          const distinct = order.flatMap((_, i) => found.get(i) ?? []).filter((e) => !seen.has(e.c.videoId) && seen.add(e.c.videoId));
          return rankArtistSongs(distinct, (e) => ({ appleIndex: appleIndex.get(songKey(e.song)) ?? catalog.length, releaseDate: e.song.releaseDate, views: e.c.views }));
        };
        // Matching a song parses a large YouTube answer, and one worker may only spend about two
        // seconds of CPU, so the songs are matched by other workers of this function, a few each.
        const batches: number[][] = [];
        for (let i = 0; i < order.length; i += 4) batches.push(order.slice(i, i + 4).map((_, j) => i + j));
        await mapLimited(batches, 8, async (batch) => {
          const videos = await resolveRemote(src, batch.map((i) => ({ title: order[i].trackName, artist: order[i].artistName })), token);
          batch.forEach((i, j) => { if (videos[j]) found.set(i, { song: order[i], c: videos[j]! }); });
        });
        const all = st.ranked();
        if (all.length > 0) {
          await saveTracks(all.map(artistTrack));
          await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(all)})
                    on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
        }
        return all;
       } catch (e) {
        console.error("artist search failed", String(e));
        return [];
       } finally {
        artistBuilds.delete(artist);
       }
      })();
      state = st;
      artistBuilds.set(artist, st);
      // deno-lint-ignore no-explicit-any
      (globalThis as any).EdgeRuntime?.waitUntil?.(st.done);
    }
    const finished = await Promise.race([state.done, new Promise<null>((r) => setTimeout(() => r(null), 8_000))]);
    entries = finished ?? state.ranked();
    // Still matching in the background: save what is shown now, so likes and history work.
    if (!finished) await saveTracks(entries.map(artistTrack));
  }
  const now = new Date().toISOString();
  const tracks = entries.map(artistTrack);
  return tracks.map((c) => ({
    track: { videoId: c.videoId, title: c.title, channel: c.channel, thumbnailUrl: c.thumbnailUrl, durationSeconds: c.durationSeconds },
    scorecard: { id: `rel:${c.videoId}`, videoId: c.videoId, query: typed, score: 90, reasons: [src.kind === "album" ? "On the album in Apple's catalog" : "Song in Apple's catalog", "Official video"], tags: ["official"], createdAt: now },
  }));
}

/** Songs matched to their videos by another worker of this function (POST /resolve-batch). */
async function resolveRemote(src: ListSource, songs: { title: string; artist: string }[], token: string): Promise<(Candidate | null)[]> {
  try {
    const res = await fetch(`${Deno.env.get("SUPABASE_URL")}/functions/v1/musie-api/resolve-batch`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Musie-Token": token },
      body: JSON.stringify({ kind: src.kind, id: src.id, songs }),
      signal: AbortSignal.timeout(60_000),
    });
    if (!res.ok) {
      console.error("resolve batch error", res.status);
      return songs.map(() => null);
    }
    const videos = (await res.json())?.videos;
    return Array.isArray(videos) ? songs.map((_, i) => videos[i] ?? null) : songs.map(() => null);
  } catch (e) {
    console.error("resolve batch failed", String(e));
    return songs.map(() => null);
  }
}

/** Runs `work` over `items`, at most `limit` at a time, keeping order. */
async function mapLimited<T, R>(items: T[], limit: number, work: (item: T) => Promise<R>): Promise<R[]> {
  const out: R[] = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (next < items.length) {
      const i = next++;
      out[i] = await work(items[i]);
    }
  }));
  return out;
}

/**
 * The most popular official music on YouTube right now. Videos are cached for an hour per region;
 * only official releases are shown (Apple's catalog or an official upload), under their clean names.
 */
async function trending(region: string): Promise<Pick[]> {
  const key = `trending:${region}`;
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '1 hour'`;
  let candidates = cached.length > 0 ? cached[0].payload as Candidate[] : null;
  if (!candidates) {
    const data = await youtube("videos", { part: "snippet,contentDetails,status", chart: "mostPopular", videoCategoryId: "10", regionCode: region, maxResults: "30" });
    candidates = [];
    for (const v of (data.items as Array<Record<string, any>> | undefined) ?? []) {
      if (v.status?.embeddable === false) continue;
      const sn = v.snippet ?? {};
      const durationSeconds = parseIsoDuration(v.contentDetails?.duration);
      if (durationSeconds !== null && (durationSeconds < 75 || durationSeconds > 15 * 60)) continue;
      candidates.push({
        videoId: v.id,
        title: decodeEntities(cleanText(sn.title, 140)),
        channel: decodeEntities(cleanText(sn.channelTitle, 80)),
        description: "",
        thumbnailUrl: sn.thumbnails?.high?.url ?? sn.thumbnails?.medium?.url ?? null,
        durationSeconds,
        publishedAt: sn.publishedAt ?? null,
      });
    }
    await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(candidates)})
              on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
  }
  const scored = await mapLimited(candidates, 4, async (c) => {
    const { song, artist } = guessSongArtist(c.title, c.channel);
    return { c, o: officialScore(c, await itunes(`${artist} ${song}`, 25)) };
  });
  const seen = new Set<string>();
  const releases: Candidate[] = [];
  for (const { c, o } of scored) {
    if (!o.release || o.score < MIN_OFFICIAL_SCORE) continue;
    const id = `${o.release.song}|${o.release.artist}`.toLowerCase();
    if (seen.has(id)) continue;
    seen.add(id);
    releases.push(asRelease(c, o));
  }
  await saveTracks(releases);
  return releases.map((c) => ({
    track: { videoId: c.videoId, title: c.title, channel: c.channel, thumbnailUrl: c.thumbnailUrl, durationSeconds: c.durationSeconds },
    scorecard: null as unknown as ScorecardDTO,
  }));
}

// ---------- "Inspired by" playlists ----------

/**
 * A playlist curated by the AI from the song that's playing (brief first, then 20 songs, of which up
 * to 15 that Apple's catalog confirms are kept), shown with
 * Apple's covers. Cached a week per song for everyone. No YouTube search happens here: a song is
 * looked up on YouTube only when it's played (see resolveSong), which keeps the daily quota for plays.
 */
async function inspired(deviceId: string, seed: { title: string; artist: string }): Promise<InspiredPlaylist> {
  const key = `inspired:v5:${plainKey(seed.artist)}|${plainKey(seed.title)}`;
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '7 days'`;
  if (cached.length > 0) return cached[0].payload as InspiredPlaylist;
  if (!inspiredLimiter.allow(deviceId)) throw new HttpError(429, "That's a lot of playlists. Try again in a bit.");
  const playlist = await verifyPlaylist(sanitizeInspired(await openai(INSPIRED_PROMPT, { song: seed.title, artist: seed.artist }, INSPIRED_SCHEMA), seed));
  if (playlist.songs.length > 0) {
    await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(playlist)})
              on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
  }
  return playlist;
}

/**
 * The AI's songs checked against Apple's catalog (the US one, then Mexico's for Latin music it
 * lacks), which also gives each its cover and clean name. Songs Apple doesn't know may be made up,
 * so they're dropped when enough checked songs remain.
 */
async function verifyPlaylist(playlist: InspiredPlaylist, max = 15, enough = 8): Promise<InspiredPlaylist> {
  // Each song is checked against Apple's catalog (the US one, then Mexico's for Latin music it
  // lacks), which also gives its cover. Songs Apple doesn't know may be made up, so they're dropped
  // when enough checked songs remain. Songs go in batches, in order, and checking stops once `max`
  // have passed: the rest would be thrown away, and each check costs Apple lookups.
  const check = async (song: InspiredPlaylist["songs"][number]) => {
    const term = `${song.artist} ${song.title}`;
    // Artist and title first; then the title alone (an artist's big hits can crowd a song out of
    // the first answer); then Mexico's catalog.
    const match = catalogMatch(song, await itunes(term, 25)) ??
      catalogMatch(song, await itunes(song.title, 50, "US", true)) ??
      catalogMatch(song, await itunes(term, 25, "MX"));
    if (!match) return false;
    song.title = cleanText(match.trackName, 100);
    song.artist = cleanText(match.artistName, 80);
    song.album = cleanText(match.collectionName, 100) || null;
    song.artworkUrl = bigArtwork(match.artworkUrl100);
    return true;
  };
  const verified: boolean[] = [];
  for (let i = 0; i < playlist.songs.length; i += 8) {
    verified.push(...await mapLimited(playlist.songs.slice(i, i + 8), 6, check));
    if (verified.filter(Boolean).length >= max) break;
  }
  playlist.songs = keepVerified(playlist.songs.slice(0, verified.length), verified, max, enough);
  return playlist;
}

// ---------- Mood playlists ----------

/** How many plays in a mood before its playlist is curated again with what they taught. */
const MOOD_STEP = 3;

type MoodSong = { title: string; artist: string; year: null; album: null; artworkUrl: string | null; videoId: string; durationSeconds: number | null };

/**
 * A playlist for a mood, picked by the AI ONLY from the listener's liked songs (one per artist),
 * shaped by what they finished, liked and skipped in that mood, and picked again every few plays
 * or when they like more songs. Every song is the very video they liked, so it plays straight away.
 * `fresh` asks for a new pick now.
 */
async function moodPlaylist(deviceId: string, mood: Mood, fresh: boolean): Promise<{ seed: { title: string; artist: string }; name: string; brief: string; songs: MoodSong[]; tunedBy: number }> {
  const likes = await likedTracks(deviceId);
  if (likes.length === 0) throw new HttpError(400, "Like a few songs first: moods are made from your likes.");
  const rows = await sql`select title, artist, signal from musie.mood_feedback
                         where device_id = ${deviceId} and mood = ${mood.id} order by created_at desc limit 80`;
  const plays = rows.length;
  const step = Math.floor(plays / MOOD_STEP);
  const key = `mood:v2:${deviceId}:${mood.id}:${likes.length}:${likes[0].videoId}:${step}`;
  if (!fresh) {
    const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '7 days'`;
    if (cached.length > 0) return { ...cached[0].payload, tunedBy: plays };
  }
  if (!inspiredLimiter.allow(deviceId)) throw new HttpError(429, "That's a lot of playlists. Try again in a bit.");
  const taste = moodTaste(rows as unknown as MoodSignal[]);
  const pool = withoutSkipped(likes, taste.skipped);
  const raw = await openai(MOOD_LIKES_PROMPT, {
    mood: mood.name,
    sound: mood.sound,
    liked: pool.map((l, i) => ({ n: i, title: l.title, artist: l.artist })),
    loved: taste.loved,
    skipped: taste.skipped,
    ...(fresh ? { note: "The listener asked for fresh picks: choose a different set and order than before where the mood allows." } : {}),
  }, PICKS_SCHEMA);
  const chosen = pickFromLikes(raw, pool, 20);
  const r = raw as { name?: unknown; brief?: unknown };
  const playlist = {
    seed: { title: mood.name, artist: "Musie" },
    name: cleanText(r?.name, 40) || mood.name,
    brief: cleanText(r?.brief, 300),
    songs: chosen.map((c): MoodSong => ({ title: c.title, artist: c.artist, year: null, album: null, artworkUrl: c.thumbnailUrl, videoId: c.videoId, durationSeconds: c.durationSeconds })),
  };
  if (playlist.songs.length > 0) {
    await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json(playlist)})
              on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
  }
  return { ...playlist, tunedBy: plays };
}

/** The official YouTube video for a song by name, or null. Cached a month for everyone. */
async function resolveSong(song: { title: string; artist: string }, knownCatalog?: CatalogSong[]): Promise<Candidate | null> {
  const key = `resolve:v3:${plainKey(song.artist)}|${plainKey(song.title)}`;
  const cached = await sql`select payload from musie.search_cache where cache_key = ${key} and created_at > now() - interval '30 days'`;
  if (cached.length > 0) return (cached[0].payload as { c: Candidate | null }).c;
  const term = `${song.artist} ${song.title}`;
  // A song Musie already found (from search, trending or another playlist) costs no YouTube search.
  // (Not for an artist's list, where the most-viewed official video is wanted.)
  if (!knownCatalog) {
    const known = (await knownVideos([{ trackName: song.title, artistName: song.artist }])).get(songKey({ trackName: song.title, artistName: song.artist }));
    if (known) return known;
  }
  const [candidates, catalog] = await Promise.all([searchYouTube(term), knownCatalog ?? itunes(term, 25)]);
  let best: { c: Candidate; score: number } | null = null;
  candidates.forEach((c, rank) => {
    const o = officialScore(c, catalog);
    let pick: Candidate | null = null, score = 0;
    if (o.release && o.score >= MIN_OFFICIAL_SCORE &&
        Math.max(overlap(song.title, o.release.song), overlap(o.release.song, song.title)) >= 0.6 &&
        overlap(song.artist, `${o.release.artist} ${c.channel} ${c.title}`) >= 0.5) {
      pick = asRelease(c, o);
      score = o.score;
    } else {
      // An official video on the label's channel rather than the artist's.
      const label = labelRelease(c, song);
      if (label) {
        pick = { ...c, title: cleanText(label.song, 140), channel: cleanText(label.artist, 80) };
        score = 65;
      }
    }
    if (!pick) return;
    score -= rank * 2; // YouTube's order breaks near-ties
    // The real video has by far the most views: a fan re-upload titled "Official Video" (4 million)
    // must not beat the artist's own (1.8 billion).
    if (c.views && c.views > 0) score += 12 * Math.log10(c.views);
    if (!best || score > best.score) best = { c: pick, score };
  });
  const found = (best as { c: Candidate } | null)?.c ?? null;
  await sql`insert into musie.search_cache (cache_key, payload) values (${key}, ${sql.json({ c: found })})
            on conflict (cache_key) do update set payload = excluded.payload, created_at = now()`;
  return found;
}

// ---------- Playlists ----------

async function playlistSummaries(deviceId: string) {
  const rows = await sql`select p.*, (select count(*) from musie.playlist_items i where i.playlist_id = p.id)::int as track_count
                         from musie.playlists p where p.device_id = ${deviceId} order by p.updated_at desc limit 200`;
  return rows.map((p) => ({
    id: p.id, name: p.name, mood: p.mood, description: p.description, isGenerated: p.is_generated,
    trackCount: p.track_count, updatedAt: new Date(p.updated_at).toISOString(),
  }));
}

async function playlistDetail(deviceId: string, id: string) {
  const [p] = await sql`select * from musie.playlists where id = ${id} and device_id = ${deviceId}`;
  if (!p) throw new HttpError(404, "Playlist not found");
  const items = await sql`select t.*, s.id as s_id, s.query as s_query, s.score as s_score, s.reasons as s_reasons, s.mood_tags as s_tags, s.created_at as s_created
                          from musie.playlist_items i join musie.tracks t on t.video_id = i.video_id
                          left join musie.scorecards s on s.id = i.scorecard_id
                          where i.playlist_id = ${id} order by i.position`;
  return {
    id: p.id, name: p.name, mood: p.mood, description: p.description, isGenerated: p.is_generated,
    trackCount: items.length, updatedAt: new Date(p.updated_at).toISOString(),
    items: items.map((r) => ({
      track: trackDTO(r),
      scorecard: r.s_id
        ? scorecardDTO({ id: r.s_id, video_id: r.video_id, query: r.s_query, score: r.s_score, reasons: r.s_reasons, mood_tags: r.s_tags, created_at: r.s_created })
        : null,
    })),
  };
}

async function createPlaylist(deviceId: string, name: string, mood: string, description: string, generated: boolean, items: { videoId: string; scorecardId: string | null }[]) {
  return await sql.begin(async (tx) => {
    const [p] = await tx`insert into musie.playlists (device_id, name, mood, description, is_generated)
                         values (${deviceId}, ${name}, ${mood}, ${description}, ${generated}) returning id`;
    let position = 0;
    for (const it of items) {
      await tx`insert into musie.playlist_items (playlist_id, video_id, position, scorecard_id)
               select ${p.id}, ${it.videoId}, ${position}, s.id
               from musie.tracks t left join musie.scorecards s on s.id = ${it.scorecardId} and s.device_id = ${deviceId}
               where t.video_id = ${it.videoId}
               on conflict do nothing`;
      position++;
    }
    return p.id as string;
  });
}

type LikedTrack = { videoId: string; title: string; artist: string; thumbnailUrl: string | null; durationSeconds: number | null };

/** The listener's liked songs, newest first, each with its clean song and artist name for the AI. */
async function likedTracks(deviceId: string): Promise<LikedTrack[]> {
  const rows = await sql`select t.video_id, t.title, t.channel, t.thumbnail_url, t.duration_seconds
                         from musie.likes l join musie.tracks t on t.video_id = l.video_id
                         where l.device_id = ${deviceId} order by l.created_at desc limit 300`;
  return rows.map((r) => ({ videoId: r.video_id, ...likedSong(String(r.title), String(r.channel)), thumbnailUrl: r.thumbnail_url, durationSeconds: r.duration_seconds }));
}

/**
 * A playlist of NEW songs the AI curates (never one the listener liked, one per artist): Apple's
 * catalog confirms each, and each is matched to its official video under its clean name.
 */
async function curatedPlaylist(deviceId: string, likes: LikedTrack[], prompt: string, input: Record<string, unknown>, mood: string, prefix: string) {
  if (!aiLimiter.allow(deviceId)) throw new HttpError(429, "That's a lot of mixing. Try again in a bit.");
  const keys = likedKeys(likes);
  const likedIds = new Set(likes.map((l) => l.videoId));
  // What earlier AI playlists taught: songs they got lately or reacted to never come back, and
  // artists they keep skipping stay out.
  const { taste, recent } = await heardInMixes(deviceId);
  const used = likedKeys([...recent, ...taste.loved, ...taste.skipped]);
  const noArtists = skippedArtists(taste);
  const fresh = (s: { title: string; artist: string }) => !isLiked(s, keys) && !isLiked(s, used) && !byArtist(s, noArtists);
  const heard = {
    ...(taste.loved.length ? { loved: taste.loved } : {}),
    ...(taste.skipped.length ? { skipped: taste.skipped } : {}),
    ...(noArtists.length ? { skippedArtists: noArtists } : {}),
    ...(recent.length ? { recent: recent.slice(0, 80) } : {}),
  };
  const raw = await openai(prompt, { ...input, liked: likes.slice(0, 150).map((l) => ({ title: l.title, artist: l.artist })), ...heard }, INSPIRED_SCHEMA);
  const list = sanitizeInspired(raw, { title: "", artist: "" }, 1, 30);
  list.songs = list.songs.filter(fresh);
  const checked = await verifyPlaylist(list, 24);
  // Apple's names can show a liked or already-heard song the AI spelled differently: drop those too.
  // Original studio versions only: no remixes, radio mixes, live takes or edits.
  const VERSIONED = /[\(\[-][^\)\]]*\b(remix|mix|live|edit|version|sped up|slowed|acoustic|remaster(ed)?)\b/i;
  const songs = checked.songs.filter((s) => fresh(s) && !VERSIONED.test(s.title)).slice(0, 24);
  const found = await mapLimited(songs, 8, (s) => resolveSong(s).catch(() => null));
  const seen = new Set<string>();
  const artists = new Set<string>();
  const picks: Candidate[] = [];
  found.forEach((c, i) => {
    if (!c || likedIds.has(c.videoId) || seen.has(c.videoId) || !fresh({ title: c.title, artist: c.channel })) return;
    const artist = leadArtistKey(songs[i].artist) || plainKey(songs[i].artist);
    if (artists.has(artist)) return;
    seen.add(c.videoId);
    artists.add(artist);
    picks.push({ ...c, thumbnailUrl: songs[i].artworkUrl ?? c.thumbnailUrl });
  });
  if (picks.length === 0) throw new HttpError(502, "Couldn't build that playlist right now. Try again.");
  const top = picks.slice(0, 20);
  await saveTracks(top);
  const name = `${prefix}${checked.name || "New Finds"}`.slice(0, 48);
  const id = await createPlaylist(deviceId, name, mood, checked.brief, true, top.map((c) => ({ videoId: c.videoId, scorecardId: null })));
  return await playlistDetail(deviceId, id);
}

/**
 * What the listener did with songs from earlier AI playlists of new songs (played through, liked,
 * skipped), and the songs those playlists held lately, by clean song and artist name.
 */
async function heardInMixes(deviceId: string) {
  const [signals, items] = await Promise.all([
    sql`select title, artist, signal from musie.mood_feedback
        where device_id = ${deviceId} and mood = ${MIX_FEEDBACK} order by created_at desc limit 300`,
    sql`select t.title, t.channel from musie.playlists p
        join musie.playlist_items i on i.playlist_id = p.id
        join musie.tracks t on t.video_id = i.video_id
        where p.device_id = ${deviceId} and p.is_generated and p.created_at > now() - interval '60 days'
        order by p.created_at desc, i.position limit 200`,
  ]);
  return {
    taste: moodTaste(signals as unknown as MoodSignal[], 40),
    recent: items.map((r) => likedSong(String(r.title), String(r.channel))),
  };
}

/** "Auto Playlist from My Likes": new songs in the listener's taste, never one they liked. */
async function playlistFromLikes(deviceId: string) {
  const likes = await likedTracks(deviceId);
  if (likes.length === 0) throw new HttpError(400, "Like a few songs first.");
  // Each auto mix picks one mood; skip the ones it picked lately so the next is a different lane.
  // Their briefs name the mood and its sound (their names are only evocative titles).
  const recent = await sql`select name, description from musie.playlists where device_id = ${deviceId} and mood = 'From your likes'
                           order by created_at desc limit 4`;
  const avoid = recent.map((r) => String(r.description || "").trim() || String(r.name).replace(/^Your Mix: /, ""));
  return await curatedPlaylist(deviceId, likes, LIKES_PROMPT, avoid.length ? { avoid } : {}, "From your likes", "Your Mix: ");
}

/** "New Playlist from a Mood": songs that fit what was typed, one per artist, none the listener liked. */
async function generatePlaylist(deviceId: string, requested: string) {
  const mood = cleanText(requested, 200);
  if (!mood) return await playlistFromLikes(deviceId);
  const likes = await likedTracks(deviceId);
  return await curatedPlaylist(deviceId, likes, TYPED_MOOD_PROMPT, { mood }, mood, "");
}

// ---------- Router ----------

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const VIDEO_ID = /^[A-Za-z0-9_-]{11}$/;

function videoId(value: unknown): string {
  const id = String(value ?? "");
  if (!VIDEO_ID.test(id)) throw new HttpError(400, "Invalid video id");
  return id;
}

async function route(req: Request): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname.replace(/^.*\/musie-api/, "") || "/";
  const method = req.method;
  const body: Record<string, any> = method === "POST" || method === "PUT" ? await req.json().catch(() => ({})) : {};

  if (method === "GET" && path === "/health") {
    let database = false;
    try {
      await sql`select 1 from musie.devices limit 1`;
      database = true;
    } catch (e) {
      console.error("health db", e);
    }
    return json({ ok: true, database, openai: Boolean(Deno.env.get("OPENAI_API_KEY")), youtube: Boolean(Deno.env.get("YOUTUBE_API_KEY")) });
  }

  if (method === "POST" && path === "/register") {
    const ip = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? "unknown";
    if (!registerLimiter.allow(ip)) throw new HttpError(429, "Too many sign-ups from this network.");
    const token = randomToken();
    const [row] = await sql`insert into musie.devices (token_hash) values (${await sha256(token)}) returning id`;
    return json({ deviceId: row.id, token });
  }

  const deviceId = await authenticate(req);

  if (method === "POST" && path === "/songs") {
    const query = cleanText(body.query, 120);
    if (query.length < 2) throw new HttpError(400, "Type a song or an artist.");
    const picks = await songSearch(query, req.headers.get("x-musie-token") ?? "");
    return json({ query, interpretation: "", playlistName: query, moodTags: [], picks });
  }

  if (method === "POST" && path === "/resolve-batch") {
    const id = cleanText(body.id, 80);
    const src: ListSource | null = id ? { kind: body.kind === "album" ? "album" : "artist", id: body.kind === "album" ? id : plainKey(id) } : null;
    const songs = (Array.isArray(body.songs) ? body.songs : []).slice(0, 4)
      .map((s: Record<string, unknown>) => ({ title: cleanText(s?.title, 100), artist: cleanText(s?.artist, 80) }));
    const catalog = src ? await sourceCatalog(src) : [];
    const videos = [];
    for (const s of songs) {
      videos.push(s.title && s.artist ? await resolveSong(s, catalog.length ? catalog : undefined).catch(() => null) : null);
    }
    return json({ videos });
  }

  if (method === "POST" && path === "/inspired") {
    const title = cleanText(body.title, 120), artist = cleanText(body.artist, 80);
    if (!title || !artist) throw new HttpError(400, "Which song?");
    return json(await inspired(deviceId, { title, artist }));
  }

  if (method === "POST" && path === "/inspired/play") {
    const songs = (Array.isArray(body.songs) ? body.songs : []).slice(0, 4)
      .map((s: Record<string, unknown>) => ({ title: cleanText(s?.title, 100), artist: cleanText(s?.artist, 80) }))
      .filter((s: { title: string; artist: string }) => s.title && s.artist);
    const found = await Promise.all(songs.map((s: { title: string; artist: string }) => resolveSong(s)));
    const kept = found.filter((c): c is Candidate => c !== null);
    await saveTracks(kept);
    return json({
      picks: kept.map((c) => ({
        track: { videoId: c.videoId, title: c.title, channel: c.channel, thumbnailUrl: c.thumbnailUrl, durationSeconds: c.durationSeconds },
        scorecard: null,
      })),
      missing: songs.filter((_: unknown, i: number) => found[i] === null),
    });
  }

  if (method === "POST" && path === "/moods/playlist") {
    const mood = moodById(body.mood);
    if (!mood) throw new HttpError(400, "Which mood?");
    return json(await moodPlaylist(deviceId, mood, body.fresh === true));
  }

  if (method === "POST" && path === "/moods/feedback") {
    // A Mood screen mood, or "mix" for a song played from an AI playlist of new songs.
    const mood = body.mood === MIX_FEEDBACK ? { id: MIX_FEEDBACK } : moodById(body.mood);
    const title = cleanText(body.title, 120), artist = cleanText(body.artist, 80);
    const signal = ["played", "skipped", "liked"].includes(body.signal) ? String(body.signal) : null;
    if (!mood || !title || !artist || !signal) throw new HttpError(400, "Invalid feedback");
    if (!feedbackLimiter.allow(deviceId)) return json({ ok: false });
    await sql`insert into musie.mood_feedback (device_id, mood, title, artist, signal)
              values (${deviceId}, ${mood.id}, ${title}, ${artist}, ${signal})`;
    return json({ ok: true });
  }

  if (method === "GET" && path === "/trending") {
    const region = /^[A-Z]{2}$/.test(url.searchParams.get("region") ?? "") ? url.searchParams.get("region")! : "US";
    return json({ picks: await trending(region) });
  }

  if (method === "POST" && path === "/search") {
    const mood = cleanText(body.query, 200);
    if (mood.length < 2) throw new HttpError(400, "Type a mood, a scene or a song.");
    const exclude = Array.isArray(body.exclude) ? body.exclude.map(String).filter((id: string) => VIDEO_ID.test(id)).slice(0, 200) : [];
    const round = Math.max(0, Math.min(10, Number(body.round) || 0));
    const { plan, picks } = await moodSearch(deviceId, mood, exclude, round);
    return json({ query: mood, interpretation: plan.interpretation, playlistName: plan.playlistName, moodTags: plan.moodTags, picks });
  }

  if (method === "GET" && path === "/playlists") return json({ playlists: await playlistSummaries(deviceId) });

  if (method === "POST" && path === "/playlists") {
    const name = cleanText(body.name, 48);
    if (!name) throw new HttpError(400, "Give the playlist a name.");
    const items = Array.isArray(body.items) ? body.items.slice(0, 200).map((i: Record<string, unknown>) => ({
      videoId: videoId(i.videoId),
      scorecardId: typeof i.scorecardId === "string" && UUID.test(i.scorecardId) ? i.scorecardId : null,
    })) : [];
    const id = await createPlaylist(deviceId, name, cleanText(body.mood, 200), cleanText(body.description, 300), false, items);
    return json(await playlistDetail(deviceId, id));
  }

  if (method === "POST" && path === "/playlists/generate") return json(await generatePlaylist(deviceId, String(body.mood ?? "")));

  const playlistMatch = /^\/playlists\/([0-9a-f-]{36})$/i.exec(path);
  if (playlistMatch) {
    const id = playlistMatch[1]!;
    if (method === "GET") return json(await playlistDetail(deviceId, id));
    if (method === "DELETE") {
      await sql`delete from musie.playlists where id = ${id} and device_id = ${deviceId}`;
      return json({ ok: true });
    }
  }

  if (method === "POST" && path === "/history") {
    const id = videoId(body.videoId);
    const scorecardId = typeof body.scorecardId === "string" && UUID.test(body.scorecardId) ? body.scorecardId : null;
    await sql`insert into musie.history (device_id, video_id, query, scorecard_id)
              select ${deviceId}, ${id}, ${cleanText(body.query, 200) || null}, (select s.id from musie.scorecards s where s.id = ${scorecardId} and s.device_id = ${deviceId})
              where exists (select 1 from musie.tracks where video_id = ${id})`;
    return json({ ok: true });
  }

  if (method === "GET" && path === "/history") {
    const rows = await sql`select distinct on (h.video_id) h.played_at, h.query, t.*, s.id as s_id, s.query as s_query, s.score as s_score, s.reasons as s_reasons, s.mood_tags as s_tags, s.created_at as s_created
                           from musie.history h join musie.tracks t on t.video_id = h.video_id
                           left join musie.scorecards s on s.id = h.scorecard_id
                           where h.device_id = ${deviceId} order by h.video_id, h.played_at desc`;
    rows.sort((a, b) => +new Date(b.played_at) - +new Date(a.played_at));
    return json({
      items: rows.slice(0, 100).map((r) => ({
        playedAt: new Date(r.played_at).toISOString(),
        track: trackDTO(r),
        scorecard: r.s_id ? scorecardDTO({ id: r.s_id, video_id: r.video_id, query: r.s_query, score: r.s_score, reasons: r.s_reasons, mood_tags: r.s_tags, created_at: r.s_created }) : null,
      })),
    });
  }

  if (method === "GET" && path === "/likes") {
    const rows = await sql`select t.*, l.created_at as liked_at from musie.likes l join musie.tracks t on t.video_id = l.video_id
                           where l.device_id = ${deviceId} order by l.created_at desc limit 500`;
    return json({ items: rows.map((r) => ({ likedAt: new Date(r.liked_at).toISOString(), track: trackDTO(r) })) });
  }

  if (method === "POST" && path === "/likes") {
    const id = videoId(body.videoId);
    if (body.liked === false) {
      await sql`delete from musie.likes where device_id = ${deviceId} and video_id = ${id}`;
    } else {
      await sql`insert into musie.likes (device_id, video_id) select ${deviceId}, ${id}
                where exists (select 1 from musie.tracks where video_id = ${id}) on conflict do nothing`;
    }
    return json({ ok: true, liked: body.liked !== false });
  }

  if (method === "GET" && path === "/scorecards") {
    const rows = await sql`select * from musie.scorecards where device_id = ${deviceId} order by created_at desc limit 100`;
    return json({ items: rows.map(scorecardDTO) });
  }

  throw new HttpError(404, "Not found");
}

Deno.serve(async (req) => {
  try {
    return await route(req);
  } catch (e) {
    if (e instanceof HttpError) return json({ error: e.message }, e.status);
    console.error(e);
    return json({ error: "Server error" }, 500);
  }
});
