import { assert, assertEquals } from "jsr:@std/assert@1";
import { cleanNowPlaying, FRIEND_CODE_ALPHABET, friendDTO, isListening, newFriendCode, normalizeFriendCode } from "./friends.ts";

Deno.test("friend codes: six unambiguous characters, typed any way", () => {
  const code = newFriendCode();
  assertEquals(code.length, 6);
  assert([...code].every((c) => FRIEND_CODE_ALPHABET.includes(c)));
  assertEquals(normalizeFriendCode("k7q-4f2"), "K7Q4F2");
  assertEquals(normalizeFriendCode(" K7Q 4F2 "), "K7Q4F2");
  assertEquals(normalizeFriendCode("K7Q4F"), "");
  assertEquals(normalizeFriendCode(null), "");
});

Deno.test("now playing: cleaned, or cleared", () => {
  const np = cleanNowPlaying({ videoId: "dQw4w9WgXcQ", title: " Retrograde ", artist: "James Blake", artworkUrl: "https://x/y.jpg", playing: true, duration: 223 });
  assertEquals(np, { videoId: "dQw4w9WgXcQ", title: "Retrograde", artist: "James Blake", artworkUrl: "https://x/y.jpg", playing: true, duration: 223 });
  assertEquals(cleanNowPlaying({ clear: true }), null);
  assertEquals(cleanNowPlaying({ videoId: "bad" }), null);
  assertEquals(cleanNowPlaying({ videoId: "dQw4w9WgXcQ", artworkUrl: "javascript:x" })?.artworkUrl, null);
});

Deno.test("listening now only while the song could still be playing", () => {
  const np = { videoId: "dQw4w9WgXcQ", title: "t", artist: "a", artworkUrl: null, playing: true, duration: 200 };
  const now = new Date("2026-12-07T12:00:00Z");
  assert(isListening(np, new Date(now.getTime() - 100_000), now));
  assert(!isListening(np, new Date(now.getTime() - 400_000), now));
  assert(!isListening({ ...np, playing: false }, new Date(now.getTime() - 10_000), now));
  const dto = friendDTO({ id: "f", display_name: "Maya", now_playing: np, now_playing_at: new Date(now.getTime() - 5_000) }, now);
  assertEquals(dto.live, true);
  assertEquals(dto.name, "Maya");
});
