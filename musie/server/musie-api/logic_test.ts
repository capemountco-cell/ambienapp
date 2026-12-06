import { assert, assertEquals } from "jsr:@std/assert@1";
import {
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
