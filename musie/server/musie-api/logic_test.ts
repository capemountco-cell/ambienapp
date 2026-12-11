import { assert, assertEquals } from "jsr:@std/assert@1";
import {
  likedKeys,
  isLiked,
  baseSongKey,
  channelTake,
  isTake,
  hasSeveralTakes,
  popularFirst,
  parseClock,
  parseSiteSearch,
  canonicalQuery,
  searchedArtist,
  artistSongOrder,
  rankArtistSongs,
  searchedAlbum,
  albumKey,
  albumHits,
  albumSongOrder,
  albumFromSongs,
  songKey,
  uniqueSongs,
  keepVerified,
  labelRelease,
  catalogMatch,
  sanitizeInspired,
  type Candidate,
  cleanText,
  decodeEntities,
  isSongLength,
  mergeCandidates,
  moodFromLikes,
  parseIsoDuration,
  RateLimiter,
  sanitizePlan,
  sanitizeScores,
  scoreSong,
  words,
  moodById,
  moodTaste,
  withoutSkipped,
  skippedArtists,
  byArtist,
  fallbackSongs,
  leadArtistKey,
  likedSong,
  pickFromLikes,
} from "./logic.ts";

function cand(id: string, duration: number | null = 200): Candidate {
  return { videoId: id, title: `t-${id}`, channel: "c", description: "", thumbnailUrl: null, durationSeconds: duration, publishedAt: null };
}

Deno.test("parseIsoDuration reads YouTube durations", () => {
  assertEquals(parseIsoDuration("PT3M15S"), 195);
  assertEquals(parseIsoDuration("PT1H2M3S"), 3723);
  assertEquals(parseIsoDuration("PT45S"), 45);
  assertEquals(parseIsoDuration("P1DT1S"), 86401);
  assertEquals(parseIsoDuration("PT"), null);
  assertEquals(parseIsoDuration("garbage"), null);
  assertEquals(parseIsoDuration(undefined), null);
});

Deno.test("isSongLength keeps songs and drops clips and loops", () => {
  assert(isSongLength(200));
  assert(isSongLength(null));
  assert(!isSongLength(20));
  assert(!isSongLength(3600));
});

Deno.test("cleanText strips control characters and caps length", () => {
  assertEquals(cleanText("  rainy\n\tnight   drive ", 100), "rainy night drive");
  assertEquals(cleanText("abcdef", 3), "abc");
  assertEquals(cleanText(null, 10), "");
});

Deno.test("decodeEntities unescapes YouTube titles", () => {
  assertEquals(decodeEntities("Don&#39;t Stop &amp; &quot;Go&quot;"), `Don't Stop & "Go"`);
});

Deno.test("sanitizePlan falls back to the mood", () => {
  const plan = sanitizePlan({}, "rainy night drive");
  assertEquals(plan.queries, ["rainy night drive music"]);
  assertEquals(plan.playlistName, "Rainy Night Drive");
  const good = sanitizePlan({ interpretation: "x", queries: ["a b", "a b", "c d", "e f", "g h"], moodTags: ["Chill"], playlistName: "Night" }, "m");
  assertEquals(good.queries, ["a b", "c d", "e f"]);
  assertEquals(good.moodTags, ["chill"]);
});

Deno.test("sanitizeScores ignores unknown ids, clamps and sorts", () => {
  const candidates = [cand("aaaaaaaaaaa"), cand("bbbbbbbbbbb"), cand("ccccccccccc")];
  const scores = sanitizeScores(
    {
      scores: [
        { videoId: "aaaaaaaaaaa", score: 40, reasons: ["ok"], tags: [] },
        { videoId: "bbbbbbbbbbb", score: 140, reasons: ["great", "very", "much", "extra"], tags: ["Synth"] },
        { videoId: "zzzzzzzzzzz", score: 99, reasons: ["made up"], tags: [] },
      ],
    },
    candidates,
  );
  assertEquals(scores.map((s) => s.videoId), ["bbbbbbbbbbb", "aaaaaaaaaaa", "ccccccccccc"]);
  assertEquals(scores[0]!.score, 100);
  assertEquals(scores[0]!.reasons.length, 3);
  assertEquals(scores[0]!.tags, ["synth"]);
  assertEquals(scores[2]!.score, 0);
});

Deno.test("sanitizeScores survives garbage", () => {
  const scores = sanitizeScores("nope", [cand("aaaaaaaaaaa")]);
  assertEquals(scores.length, 1);
  assertEquals(scores[0]!.score, 0);
});

Deno.test("mergeCandidates interleaves, dedupes and excludes", () => {
  const merged = mergeCandidates(
    [
      [cand("a"), cand("b"), cand("c")],
      [cand("b"), cand("d"), cand("e", 10)],
    ],
    new Set(["c"]),
    10,
  );
  assertEquals(merged.map((c) => c.videoId), ["a", "b", "d"]);
  assertEquals(mergeCandidates([[cand("a"), cand("b")]], new Set(), 1).length, 1);
});

Deno.test("moodFromLikes builds a prompt from titles", () => {
  assertEquals(moodFromLikes([]), null);
  assert(moodFromLikes(["Song A", "Song B"])!.includes("Song A; Song B"));
});

Deno.test("RateLimiter allows up to the limit per window", () => {
  const limiter = new RateLimiter(2, 1000);
  assert(limiter.allow("d", 0));
  assert(limiter.allow("d", 10));
  assert(!limiter.allow("d", 20));
  assert(limiter.allow("other", 20));
  assert(limiter.allow("d", 1500));
});

function vid(title: string, channel: string, duration: number | null = 200): Candidate {
  return { videoId: "abcdefghijk", title, channel, description: "", thumbnailUrl: null, durationSeconds: duration, publishedAt: null };
}

Deno.test("cleanText never cuts an emoji in half", () => {
  const text = "bad guy: https://smarturl.it/BILLIEALBUM \u{1F90D} more";
  const lone = /[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/;
  for (let max = 1; max <= text.length; max++) assertEquals(lone.test(cleanText(text, max)), false, `max ${max}`);
  // Lone surrogates already in the text are removed so Postgres JSON accepts it.
  assertEquals(cleanText("a\uD83Db", 10), "ab");
  assertEquals(cleanText("x\uDC00y", 10), "xy");
});

Deno.test("words strips accents and punctuation", () => {
  assertEquals(words("Beyoncé – CUFF IT (Official)"), ["beyonce", "cuff", "it", "official"]);
});

Deno.test("scoreSong forgives typos and ranks official uploads high", () => {
  const s = scoreSong("Billy ellish", vid("Billie Eilish - BIRDS OF A FEATHER (Official Music Video)", "BillieEilishVEVO"), 0);
  assert(s.score >= 70, `got ${s.score}`);
  assert(s.tags.includes("official"));
});

Deno.test("scoreSong drops unrelated, reaction and cover videos", () => {
  assert(scoreSong("billie eilish", vid("Billy Joel - Piano Man", "Billy Joel"), 4).score < 50);
  assert(scoreSong("billie eilish bad guy", vid("Billie Eilish - bad guy REACTION!!", "Some Reactor"), 1).score < 50);
  assert(scoreSong("bad guy billie eilish", vid("bad guy - Billie Eilish (cover)", "Singer"), 2).score < 70);
  assert(scoreSong("bad guy cover", vid("bad guy - Billie Eilish (cover)", "Singer"), 0).score >= 50);
});

Deno.test("scoreSong matches a half-typed last word", () => {
  assert(scoreSong("taylor sw", ytVid("Taylor Swift - Fortnight (Official Video)", "TaylorSwiftVEVO"), 0).score >= 80);
});

// ---------- official music ----------
import { guessSongArtist, MIN_OFFICIAL_SCORE, officialScore, type CatalogSong, bigArtwork } from "./logic.ts";

const ytVid = (title: string, channel: string, durationSeconds: number | null = 200) => ({ videoId: "abcdefghijk", title, channel, description: "", thumbnailUrl: null, durationSeconds, publishedAt: null });
const song = (trackName: string, artistName: string, secs = 200): CatalogSong => ({ trackName, artistName, collectionName: "Album", artworkUrl100: "https://x/100x100bb.jpg", trackTimeMillis: secs * 1000 });

Deno.test("guessSongArtist reads Artist - Song titles and Topic channels", () => {
  assertEquals(guessSongArtist("FUERZA REGIDA - QUE NO QUEDE HUELLA (LIVE SESSION)", "FUERZA REGIDA"), { song: "QUE NO QUEDE HUELLA", artist: "FUERZA REGIDA" });
  assertEquals(guessSongArtist("NEW LIFE (feat. Ye)", "Don Toliver - Topic"), { song: "NEW LIFE", artist: "Don Toliver" });
  assertEquals(guessSongArtist("Anuel AA ft Cosculluela, Chris Jedi | LOS DIABLOS", "Anuel AA").song.length > 0, true);
});

Deno.test("officialScore keeps official releases and drops covers and non-songs", () => {
  const catalog = [song("NEW LIFE (feat. Ye)", "Don Toliver"), song("Que No Quede Huella", "Fuerza Regida", 190)];
  const topic = officialScore(ytVid("NEW LIFE (feat. Ye)", "Don Toliver - Topic"), catalog);
  assertEquals(topic.score >= MIN_OFFICIAL_SCORE, true);
  assertEquals(topic.match?.artistName, "Don Toliver");
  const live = officialScore(ytVid("FUERZA REGIDA - QUE NO QUEDE HUELLA (LIVE SESSION)", "FUERZA REGIDA", 188), catalog);
  assertEquals(live.score >= MIN_OFFICIAL_SCORE, true);
  const cover = officialScore(ytVid("NEW LIFE - Don Toliver (cover by Sam)", "Sam Sings"), catalog);
  assertEquals(cover.score < MIN_OFFICIAL_SCORE, true);
  const wrongArtist = officialScore(ytVid("Que No Quede Huella", "Bronco"), catalog);
  assertEquals(wrongArtist.match, null);
  const unknown = officialScore(ytVid("Studio vlog day 3", "Some Creator"), catalog);
  assertEquals(unknown.score, 0);
});

Deno.test("bigArtwork asks Apple for a 600px cover", () => {
  assertEquals(bigArtwork("https://x/a/100x100bb.jpg"), "https://x/a/600x600bb.jpg");
  assertEquals(bigArtwork(null), null);
});

Deno.test("officialScore counts Spanish 'Video Oficial' uploads and reads 'Artist - Song | Album' titles", () => {
  const catalog = [song("Tití Me Preguntó", "Bad Bunny", 243)];
  const titi = officialScore(ytVid("Bad Bunny - Tití Me Preguntó (Video Oficial) | Un Verano Sin Ti", "Bad Bunny", 291), catalog);
  assertEquals(titi.match?.trackName, "Tití Me Preguntó");
  assertEquals(titi.reasons.includes("Official upload"), true);
  assertEquals(titi.score >= MIN_OFFICIAL_SCORE, true);
});

Deno.test("officialScore never labels the original video as a remix, and searches by lead artist", () => {
  const catalog = [song("Blinding Lights (Remix)", "The Weeknd & ROSALÍA"), song("Blinding Lights", "The Weeknd")];
  const original = officialScore(ytVid("The Weeknd - Blinding Lights (Official Video)", "TheWeekndVEVO"), catalog);
  assertEquals(original.match?.trackName, "Blinding Lights");
  const onlyRemix = officialScore(ytVid("Bad Bunny - Soy Peor (Video Oficial)", "Bad Bunny"), [song("Soy Peor (Mambo Remix)", "Bad Bunny & Omega")]);
  assertEquals(onlyRemix.match, null);
  const remixVideo = officialScore(ytVid("Blinding Lights (Remix) - The Weeknd, ROSALÍA", "The Weeknd"), catalog);
  assertEquals(remixVideo.match?.trackName, "Blinding Lights (Remix)");
  assertEquals(guessSongArtist("BAD BUNNY x JHAY CORTEZ - DÁKITI (Video Oficial)", "Bad Bunny").artist, "BAD BUNNY");
  assertEquals(guessSongArtist("Anuel AA ft De la Rose - SEXO NAMI", "Anuel AA"), { song: "SEXO NAMI", artist: "Anuel AA" });
});

Deno.test("officialScore ignores the album name after '|' in a title", () => {
  const catalog = [song("Un Verano Sin Ti", "Bad Bunny"), song("Tití Me Preguntó", "Bad Bunny", 243)];
  const titi = officialScore(ytVid("Bad Bunny - Tití Me Preguntó (Video Oficial) | Un Verano Sin Ti", "Bad Bunny", 291), catalog);
  assertEquals(titi.match?.trackName, "Tití Me Preguntó");
  const onlyAlbum = officialScore(ytVid("Bad Bunny - Tití Me Preguntó (Video Oficial) | Un Verano Sin Ti", "Bad Bunny", 291), [song("Un Verano Sin Ti", "Bad Bunny")]);
  assertEquals(onlyAlbum.match, null);
});

Deno.test("officialScore skips other versions but keeps album and radio versions", () => {
  const vid = ytVid("BAD BUNNY - SOY PEOR (Video Oficial)", "Bad Bunny");
  assertEquals(officialScore(vid, [song("Soy Peor (Mambo Version)", "Omega & Bad Bunny")]).match, null);
  assertEquals(officialScore(vid, [song("Soy Peor (Album Version)", "Bad Bunny")]).match?.trackName, "Soy Peor (Album Version)");
});

Deno.test("officialScore accepts official YouTube uploads that Apple's catalog lacks, under a clean name", () => {
  const titi = officialScore(ytVid("Bad Bunny - Tití Me Preguntó (Video Oficial) | Un Verano Sin Ti", "Bad Bunny", 291), []);
  assertEquals(titi.release, { song: "Tití Me Preguntó", artist: "Bad Bunny" });
  assertEquals(titi.score >= MIN_OFFICIAL_SCORE, true);
  const topic = officialScore(ytVid("Cantinero", "Anuel AA - Topic"), []);
  assertEquals(topic.release, { song: "Cantinero", artist: "Anuel AA" });
  const fanLyrics = officialScore(ytVid("Bad Bunny - DtMF (Letra)", "iPerol"), []);
  assertEquals(fanLyrics.release, null);
  const noMarker = officialScore(ytVid("LNMLDM - Hades66", "Random Uploads"), []);
  assertEquals(noMarker.release, null);
  const apple = officialScore(ytVid("NEW LIFE (feat. Ye)", "Don Toliver - Topic"), [song("NEW LIFE (feat. Ye)", "Don Toliver")]);
  assertEquals(apple.release, { song: "NEW LIFE (feat. Ye)", artist: "Don Toliver" });
});

Deno.test("official uploads use the artist's channel name for clean casing", () => {
  const dakiti = officialScore(ytVid("BAD BUNNY x JHAY CORTEZ - DÁKITI (Video Oficial)", "Bad Bunny", 214), []);
  assertEquals(dakiti.release, { song: "DÁKITI", artist: "Bad Bunny" });
});

Deno.test("sanitizeInspired drops the seed song, repeats and a third song by one artist", () => {
  const p = sanitizeInspired({
    brief: "Create a pop playlist inspired by NSYNC's \"Bye Bye Bye\" — focus on early 2000s pop.",
    name: "\"Y2K Breakup Pop\"",
    songs: [
      { title: "Bye Bye Bye", artist: "*NSYNC", year: 2000 },
      { title: "Larger Than Life", artist: "Backstreet Boys", year: 1999 },
      { title: "larger than life", artist: "Backstreet Boys", year: 1999 },
      { title: "I Want It That Way", artist: "Backstreet Boys", year: 1999 },
      { title: "Everybody (Backstreet's Back)", artist: "Backstreet Boys", year: 1997 },
      { title: "Oops!... I Did It Again", artist: "Britney Spears", year: 2000 },
      { title: "", artist: "Nobody", year: 2000 },
    ],
  }, { title: "Bye Bye Bye", artist: "NSYNC" });
  assertEquals(p.name, "Y2K Breakup Pop");
  assertEquals(p.songs.map((s) => s.title), ["Larger Than Life", "I Want It That Way", "Oops!... I Did It Again"]);
  assertEquals(p.songs[0].year, 1999);
});

Deno.test("catalogMatch prefers the original over a remix and rejects other songs", () => {
  const cat = [
    { trackName: "Toxic (Y2K Remix)", artistName: "Britney Spears", collectionName: "Remixes", artworkUrl100: null, trackTimeMillis: 200000 },
    { trackName: "Toxic", artistName: "Britney Spears", collectionName: "In the Zone", artworkUrl100: "a", trackTimeMillis: 199000 },
    { trackName: "Toxic", artistName: "A Cover Band", collectionName: "Hits", artworkUrl100: "b", trackTimeMillis: 199000 },
  ];
  assertEquals(catalogMatch({ title: "Toxic", artist: "Britney Spears" }, cat)?.collectionName, "In the Zone");
  assertEquals(catalogMatch({ title: "Lucky", artist: "Britney Spears" }, cat), null);
});

Deno.test("labelRelease accepts an official video a label posted for the asked-for song only", () => {
  const c = (title: string, channel = "Rancho Humilde"): Candidate => ({ videoId: "x", title, channel, description: "", thumbnailUrl: null, durationSeconds: 190, publishedAt: null });
  assertEquals(labelRelease(c("Junior H - Culpable [Official Video]"), { title: "Culpable", artist: "Junior H" }), { song: "Culpable", artist: "Junior H" });
  assertEquals(labelRelease(c("Junior H - Culpable (Lyric Video) | CantoYo"), { title: "Culpable", artist: "Junior H" }), null);
  assertEquals(labelRelease(c("Junior H - LA CAMA [Official Visualizer]"), { title: "Culpable", artist: "Junior H" }), null);
  assertEquals(labelRelease(c("Peso Pluma - Culpable [Official Video]"), { title: "Culpable", artist: "Junior H" }), null);
});

Deno.test("keepVerified shows confirmed songs only when there are enough, and live versions don't match", () => {
  const songs = Array.from({ length: 12 }, (_, i) => i);
  const nine = songs.map((i) => i < 9);
  assertEquals(keepVerified(songs, nine), [0, 1, 2, 3, 4, 5, 6, 7, 8]);
  const three = songs.map((i) => i % 4 === 0);
  assertEquals(keepVerified(songs, three).slice(0, 4), [0, 4, 8, 1]);
  const live = [{ trackName: "No Se Va (En Vivo)", artistName: "Grupo Frontera", collectionName: "", artworkUrl100: null, trackTimeMillis: null }];
  assertEquals(catalogMatch({ title: "No Se Va", artist: "Grupo Frontera" }, live), null);
});

Deno.test("catalogMatch ignores band words like Grupo and Banda when matching the artist", () => {
  const cat = [
    { trackName: "No Se Va", artistName: "Grupo El Regreso", collectionName: "", artworkUrl100: null, trackTimeMillis: null },
    { trackName: "El Pasado", artistName: "Banda La Ejecutiva, Uriel Barrera", collectionName: "", artworkUrl100: null, trackTimeMillis: null },
  ];
  assertEquals(catalogMatch({ title: "No Se Va", artist: "Grupo Frontera" }, cat), null);
  assertEquals(catalogMatch({ title: "El Pasado", artist: "Banda MS" }, cat), null);
  const ok = [{ trackName: "El Color de Tus Ojos", artistName: "Banda MS de Sergio Lizárraga", collectionName: "", artworkUrl100: null, trackTimeMillis: null }];
  assertEquals(catalogMatch({ title: "El Color de Tus Ojos", artist: "Banda MS" }, ok)?.artistName, "Banda MS de Sergio Lizárraga");
});

Deno.test("canonicalQuery folds an artist being typed into one search, and leaves song searches alone", () => {
  const s = (trackName: string, artistName: string) => ({ trackName, artistName, collectionName: "", artworkUrl100: null, trackTimeMillis: null });
  const billie = [s("bad guy", "Billie Eilish"), s("Lovely", "Billie Eilish & Khalid"), s("BIRDS OF A FEATHER", "Billie Eilish"), s("Happier Than Ever", "Billie Eilish"), s("Billie Jean", "Michael Jackson")];
  for (const typed of ["bil", "Bill", "billie", "billie e", "Billie Ei"]) assertEquals(canonicalQuery(typed, billie), "billie eilish");
  assertEquals(canonicalQuery("billie eilish bad guy", billie), "billie eilish bad guy");
  const thunder = [s("Thunder", "Imagine Dragons"), s("Thunder", "Imagine Dragons"), s("Thunder", "Imagine Dragons"), s("Thunderstruck", "AC/DC")];
  assertEquals(canonicalQuery("thunder", thunder), "thunder");
  assertEquals(canonicalQuery("bil", billie.slice(0, 2)), "bil"); // too few results to tell
});

Deno.test("uniqueSongs keeps one entry per song across albums and featured credits", () => {
  const s = (trackName: string, artistName: string) => ({ trackName, artistName, collectionName: "", artworkUrl100: null, trackTimeMillis: null });
  const list = uniqueSongs([s("WAP (feat. Megan Thee Stallion)", "Cardi B"), s("WAP", "Cardi B"), s("Bodak Yellow", "Cardi B")]);
  assertEquals(list.map((x) => x.trackName), ["WAP (feat. Megan Thee Stallion)", "Bodak Yellow"]);
  assertEquals(songKey(s("Beyoncé", "Café Tacvba")), "cafe tacvba|beyonce");
});

Deno.test("parseSiteSearch keeps plain videos with a length from a youtube.com search answer", () => {
  const video = (videoId: string, title: string, channel: string, length?: string) => ({
    videoRenderer: { videoId, title: { runs: [{ text: title }] }, ownerText: { runs: [{ text: channel }] },
      lengthText: length ? { simpleText: length } : undefined, thumbnail: { thumbnails: [{ url: "https://i.ytimg.com/vi/x/default.jpg" }, { url: "https://i.ytimg.com/vi/x/hq720.jpg?sqp=abc" }] } },
  });
  const raw = { contents: { twoColumnSearchResultsRenderer: { primaryContents: { sectionListRenderer: { contents: [
    { itemSectionRenderer: { contents: [
      video("DyDfgMOUjCI", "Billie Eilish - bad guy", "Billie Eilish", "3:26"),
      { adSlotRenderer: {} },
      video("liveLIVElive", "Billie Eilish radio 24/7", "Some Channel"),
      { shelfRenderer: {} },
      video("bad id", "x", "y", "1:00"),
    ] } },
    { continuationItemRenderer: {} },
  ] } } } } };
  const out = parseSiteSearch(raw);
  assertEquals(out.length, 1);
  assertEquals(out[0], { videoId: "DyDfgMOUjCI", title: "Billie Eilish - bad guy", channel: "Billie Eilish", description: "", thumbnailUrl: "https://i.ytimg.com/vi/x/hq720.jpg", durationSeconds: 206, publishedAt: null, views: null });
  assertEquals(parseSiteSearch({}), []);
  assertEquals(parseClock("1:02:03"), 3723);
  assertEquals(parseClock("LIVE"), null);
});

Deno.test("searchedArtist names the artist for a full or partial artist name only", () => {
  const s = (trackName: string, artistName: string) => ({ trackName, artistName, collectionName: "", artworkUrl100: null, trackTimeMillis: null });
  const jb = [s("Hold On", "Justin Bieber"), s("Peaches", "Justin Bieber"), s("Sorry", "Justin Bieber"), s("Baby", "Justin Bieber")];
  assertEquals(searchedArtist("Justin Bieber", jb), "justin bieber");
  assertEquals(searchedArtist("justin bi", jb), "justin bieber");
  assertEquals(searchedArtist("justin bieber peaches", jb), null);
});

Deno.test("artistSongOrder mixes popularity with how recent a song is, without versions or repeats", () => {
  const s = (trackName: string, releaseDate: string) => ({ trackName, artistName: "Justin Bieber", collectionName: "", artworkUrl100: null, trackTimeMillis: null, releaseDate });
  const now = Date.parse("2026-12-07T00:00:00Z");
  const order = artistSongOrder([
    s("Baby", "2010-01-01T00:00:00Z"), // most popular, old
    s("Sorry", "2015-10-22T00:00:00Z"),
    s("Sorry (Live)", "2016-01-01T00:00:00Z"),
    s("Sorry", "2015-11-13T00:00:00Z"), // same song on the album
    s("Old Deep Cut", "2009-01-01T00:00:00Z"),
    s("YUKON", "2026-07-11T00:00:00Z"), // new, less popular
    s("YUKON (Piano)", "2026-08-01T00:00:00Z"),
    s("Sorry - Radio Edit", "2016-01-01T00:00:00Z"),
  ], now).map((x) => x.trackName);
  assertEquals(order, ["Baby", "Sorry", "YUKON", "Old Deep Cut"]); // the new song passes the older, more popular deep cut
});

Deno.test("rankArtistSongs lifts all-time hits and new songs over old deep cuts", () => {
  const now = Date.parse("2026-12-07T00:00:00Z");
  const songs = [
    { t: "Ghost", appleIndex: 0, releaseDate: "2021-03-19", views: 400_000_000 },
    { t: "Old Deep Cut", appleIndex: 1, releaseDate: "2010-01-01", views: 2_000_000 },
    { t: "Baby", appleIndex: 2, releaseDate: "2010-01-01", views: 3_000_000_000 },
    { t: "YUKON", appleIndex: 3, releaseDate: "2026-07-11", views: 80_000_000 },
  ];
  assertEquals(rankArtistSongs(songs, (s) => s, now).map((s) => s.t), ["Ghost", "Baby", "YUKON", "Old Deep Cut"]);
});

Deno.test("searchedAlbum finds an album by name, name and artist, or the start of the name", () => {
  const albums = albumHits({ results: [
    { collectionId: 1, collectionName: "Sour - Single", artistName: "Echosmith", trackCount: 1 },
    { collectionId: 2, collectionName: "SOUR", artistName: "Olivia Rodrigo", trackCount: 11 },
    { collectionId: 3, collectionName: "Un Verano Sin Ti", artistName: "Bad Bunny", trackCount: 23 },
  ] });
  const song = (trackName: string, collectionName: string, artistName: string) =>
    ({ trackName, artistName, collectionName, artworkUrl100: null, trackTimeMillis: null });
  const songs = [song("drivers license", "SOUR", "Olivia Rodrigo"), song("Sour", "Sour - Single", "Echosmith"),
    song("Me Porto Bonito", "Un Verano Sin Ti", "Bad Bunny"), song("Tití Me Preguntó", "Un Verano Sin Ti", "Bad Bunny")];
  assertEquals(searchedAlbum("sour", albums, songs)?.collectionId, 2);
  assertEquals(searchedAlbum("Sour Olivia Rodrigo", albums, songs)?.collectionId, 2);
  assertEquals(searchedAlbum("un verano", albums, songs)?.collectionId, 3);
  // Only one of its songs among Apple's song results: a prefix is not enough.
  assertEquals(searchedAlbum("un verano", albums, songs.slice(0, 3)), null);
  assertEquals(searchedAlbum("peaches", albums, songs), null);
  assertEquals(albumKey("Purpose (Deluxe)"), "purpose");
});

Deno.test("albumSongOrder keeps track order and drops other versions", () => {
  const song = (trackName: string) => ({ trackName, artistName: "A", collectionName: "X", artworkUrl100: null, trackTimeMillis: null });
  assertEquals(albumSongOrder([song("One"), song("Two (Remix)"), song("Three"), song("One (feat. B)")]).map((s) => s.trackName), ["One", "Three"]);
});

Deno.test("albumFromSongs reads the album from Apple's song results", () => {
  const song = (collectionName: string, artistName: string) => ({ trackName: "x", artistName, collectionName, artworkUrl100: null, trackTimeMillis: null });
  const songs = [song("Un Verano Sin Ti", "Bad Bunny"), song("Un Verano Sin Ti", "Bad Bunny & Bomba Estéreo"), song("Número 7", "El Gran Combo"),
    song("Un Verano Sin Ti", "Bad Bunny"), song("Un Verano - Single", "Happy Face")];
  assertEquals(albumFromSongs("un verano", songs), { album: "Un Verano Sin Ti", artist: "Bad Bunny" });
  assertEquals(albumFromSongs("un verano", songs.slice(0, 3)), null);
  assertEquals(albumFromSongs("peaches", songs), null);
});

Deno.test("the most played take of a song leads, like a sped-up hit", () => {
  assertEquals(baseSongKey("DOD (Sped Up)", "JT"), baseSongKey("DOD", "JT"));
  assertEquals(baseSongKey("DOD - Slowed", "JT"), baseSongKey("DOD", "JT"));
  const cat = (name: string) => ({ trackName: name, artistName: "JT", collectionName: "x", artworkUrl100: null, trackTimeMillis: null });
  assertEquals(hasSeveralTakes([cat("DOD"), cat("DOD (Sped Up)")]), true);
  assertEquals(hasSeveralTakes([cat("DOD"), cat("Sideline")]), false);
  const items = [
    { k: "jt|dod", name: "DOD", views: 300_000 },
    { k: "jt|sideline", name: "Sideline", views: 2_000_000 },
    { k: "jt|dod", name: "DOD (Sped Up)", views: 4_100_000 },
  ];
  assertEquals(popularFirst(items, (i) => i.k, (i) => i.views).map((i) => i.name), ["DOD (Sped Up)", "DOD", "Sideline"]);
});

Deno.test("an official sped-up release isn't marked down", () => {
  const c = { videoId: "abcdefghijk", title: "DOD (Sped Up)", channel: "JT - Topic", description: "", thumbnailUrl: "", durationSeconds: 140, publishedAt: null };
  assert(!scoreSong("jt dod", c, 1).tags.includes("edit"));
  assert(scoreSong("jt dod", { ...c, channel: "speedy edits" }, 1).tags.includes("edit"));
});

Deno.test("a sped-up take on the artist's own channel is shown even when Apple doesn't list it", () => {
  const v = (videoId: string, title: string, channel: string, durationSeconds: number, views: number): Candidate =>
    ({ videoId, title, channel, description: "", thumbnailUrl: null, durationSeconds, publishedAt: null, views });
  const apple: CatalogSong[] = [{ trackName: "DOD", artistName: "JT", collectionName: "City Cinderella", artworkUrl100: null, trackTimeMillis: 166957 }];
  const audio = v("KbbJwOqBEWY", "JT - DOD (Official Audio)", "JTWORLD", 168, 1291900);
  const sped = v("BqP3Mn8z6JU", "DOD (Sped Up)", "JTWORLD", 151, 55785);
  const fan = v("27kkhWjNM3A", "dod - jt (slowed + reverb)", "XAVIASWRLD™", 160, 6797);
  const o = officialScore(audio, apple);
  assertEquals(o.release, { song: "DOD", artist: "JT" });
  assertEquals(officialScore(sped, apple).release, null); // Apple has no sped-up DOD
  const take = channelTake(sped, [{ c: audio, o }]);
  assertEquals(take?.release, { song: "DOD (Sped Up)", artist: "JT" });
  assert(take!.score >= MIN_OFFICIAL_SCORE);
  assertEquals(channelTake(fan, [{ c: audio, o }]), null); // someone else's edit
  assertEquals(channelTake(v("x2", "City Lights", "JTWORLD", 170, 10), [{ c: audio, o }]), null);
  // Both takes, the most played first (YouTube: 1.29M plays vs 56K).
  const order = popularFirst([{ c: sped, s: "DOD (Sped Up)" }, { c: audio, s: "DOD" }], (x) => baseSongKey(x.s, "JT"), (x) => x.c.views);
  assertEquals(order.map((x) => x.s), ["DOD", "DOD (Sped Up)"]);
});

Deno.test("titles that name another take of a song", () => {
  const t = (title: string) => isTake({ videoId: "x", title, channel: "c", description: "", thumbnailUrl: null, durationSeconds: 150, publishedAt: null });
  assertEquals([t("DOD (Sped Up)"), t("Song - Slowed"), t("JT - DOD (Official Audio)"), t("DOD")], [true, true, false, false]);
});

Deno.test("moodTaste: newest signal wins, likes always count as loved", () => {
  const t = moodTaste([
    { title: "A", artist: "X", signal: "skipped" },
    { title: "A", artist: "X", signal: "played" },
    { title: "B", artist: "Y", signal: "played" },
    { title: "C", artist: "Z", signal: "skipped" },
    { title: "C", artist: "Z", signal: "liked" },
    { title: "D", artist: "W", signal: "skipped" },
  ]);
  const names = (l: { title: string }[]) => l.map((s) => s.title).sort();
  assertEquals(names(t.loved), ["B", "C"]);
  assertEquals(names(t.skipped), ["A", "D"]);
  assertEquals(names(t.heard), ["A", "B", "C", "D"]);
});

Deno.test("withoutSkipped drops skipped songs, ignoring case", () => {
  const songs = [{ title: "Hello", artist: "Adele" }, { title: "Run", artist: "Joji" }];
  const kept = withoutSkipped(songs as never, [{ title: "hello", artist: "ADELE" }]);
  assertEquals((kept as { title: string }[]).map((s) => s.title), ["Run"]);
});

Deno.test("moodById knows the moods", () => {
  assertEquals(moodById("chill")?.name, "Chill");
  assertEquals(moodById("nope"), null);
});

Deno.test("an artist's channel with a tag run into its name counts as theirs", () => {
  const c = { videoId: "RWPCT6I-o-A", title: "Offset - Something I Need", channel: "OFFSETYRN", description: "", thumbnailUrl: null, durationSeconds: 147, publishedAt: null, views: 1550448 };
  // Apple didn't answer: YouTube alone must still show it's Offset's own upload.
  const viaYouTube = officialScore({ ...c, title: "Offset - Something I Need (Official Video)" }, []);
  assertEquals(viaYouTube.release?.artist, "OFFSETYRN");
  assert(viaYouTube.score >= 60);
});

Deno.test("fallbackSongs never leaves a clear search empty and skips reactions", () => {
  const mk = (id: string, title: string, channel: string, views: number) => ({ videoId: id, title, channel, description: "", thumbnailUrl: null, durationSeconds: 150, publishedAt: null, views });
  const out = fallbackSongs("offset something i need", [
    mk("aaaaaaaaaaa", "REACTING to Offset - Something I Need", "Some Reactor", 900000),
    mk("bbbbbbbbbbb", "Offset - Something I Need", "OFFSETYRN", 1550448),
    mk("ccccccccccc", "Offset - Something I Need (Audio)", "OFFSETYRN", 65183),
  ]);
  assertEquals(out[0].c.videoId, "bbbbbbbbbbb");
  assert(!out.some((x) => x.c.videoId === "aaaaaaaaaaa"));
});

Deno.test("auto mix: one song per lead artist", () => {
  const raw = { brief: "b", name: "n", songs: [
    { title: "Sin Pijama", artist: "Becky G & NATTI NATASHA", year: 2018 },
    { title: "Mayores", artist: "Becky G feat. Bad Bunny", year: 2017 },
    { title: "Heal", artist: "Jamal Roberts", year: 2024 },
  ] };
  const out = sanitizeInspired(raw, { title: "", artist: "" }, 1, 25);
  assertEquals(out.songs.map((s) => s.title), ["Sin Pijama", "Heal"]);
  assertEquals(leadArtistKey("Hezekiah Walker & The Love Fellowship Choir"), "hezekiah walker");
});

Deno.test("mixes and moods pick only liked songs, one per artist", () => {
  const likes = [
    likedSong("Anitta - Envolver [Official Music Video]", "Anitta"),
    { title: "Best Of You", artist: "Foo Fighters" },
    { title: "Best Of You (Live)", artist: "Foo Fighters" },
    { title: "Sin Pijama", artist: "Becky G & NATTI NATASHA" },
    { title: "EPA", artist: "Becky G" },
  ];
  assertEquals(likes[0], { title: "Envolver", artist: "Anitta" });
  const out = pickFromLikes({ picks: [1, 2, 9, 3, 1, 4, 0, -1] }, likes, 25);
  assertEquals(out.map((s) => s.title), ["Best Of You", "Sin Pijama", "Envolver"]);
  assertEquals(pickFromLikes({ picks: [0, 1, 3] }, likes, 2).length, 2);
});

Deno.test("auto mix leaves out every liked song, any take of it", () => {
  const keys = likedKeys([{ title: "Stay with Me (feat. Mary J. Blige)", artist: "Sam Smith" }, { title: "Sin Pijama", artist: "Becky G & NATTI NATASHA" }]);
  assertEquals(isLiked({ title: "Stay With Me", artist: "Sam Smith" }, keys), true);
  assertEquals(isLiked({ title: "Sin Pijama (Remix)", artist: "Becky G" }, keys), true);
  assertEquals(isLiked({ title: "Too Good at Goodbyes", artist: "Sam Smith" }, keys), false);
  assertEquals(isLiked({ title: "Mayores", artist: "Becky G" }, keys), false);
});

Deno.test("moodTaste keeps up to max songs of each kind", () => {
  const rows = Array.from({ length: 30 }, (_, i) => ({ title: `S${i}`, artist: `A${i}`, signal: "skipped" }));
  assertEquals(moodTaste(rows).skipped.length, 15);
  assertEquals(moodTaste(rows, 25).skipped.length, 25);
});

Deno.test("skippedArtists: two skips and nothing kept, by lead artist", () => {
  const t = moodTaste([
    { title: "One", artist: "Drake", signal: "skipped" },
    { title: "Two", artist: "Drake feat. Future", signal: "skipped" },
    { title: "Three", artist: "SZA", signal: "skipped" },
    { title: "Four", artist: "SZA", signal: "skipped" },
    { title: "Five", artist: "SZA", signal: "played" },
    { title: "Six", artist: "Joji", signal: "skipped" },
  ]);
  assertEquals(skippedArtists(t), ["Drake"]);
});

Deno.test("byArtist matches by lead artist", () => {
  assert(byArtist({ artist: "Drake & 21 Savage" }, ["drake"]));
  assert(!byArtist({ artist: "Drakeo the Ruler" }, ["Drake"]));
});
