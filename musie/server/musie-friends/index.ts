// musie-friends: anonymous friends for Musie. A device links up with another by its six-character
// code (or QR), and each shares what it's playing for the other's widgets. Same device tokens as
// musie-api (musie.devices); no accounts.
import postgres from "npm:postgres@3.4.5";
import { cleanNowPlaying, cleanText, decodeAvatar, friendDTO, type FriendRow, HttpError, newFriendCode, normalizeFriendCode, RateLimiter } from "./friends.ts";

const sql = postgres(Deno.env.get("SUPABASE_DB_URL") ?? "", { prepare: false, max: 3, idle_timeout: 20 });
const addLimiter = new RateLimiter(30, 3_600_000);
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
}

async function sha256(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function authenticate(req: Request): Promise<string> {
  const token = req.headers.get("x-musie-token") ?? "";
  if (token.length < 20) throw new HttpError(401, "Missing device token");
  const rows = await sql`update musie.devices set last_seen_at = now() where token_hash = ${await sha256(token)} returning id`;
  if (rows.length === 0) throw new HttpError(401, "Unknown device. Please reopen the app.");
  return rows[0].id as string;
}

type Profile = { code: string; name: string | null; avatarAt: number | null };

/** This device's friend code (made on first ask), the name friends see and when its photo last changed. */
async function profile(deviceId: string): Promise<Profile> {
  for (let attempt = 0; attempt < 8; attempt++) {
    const [row] = await sql`select friend_code, display_name, avatar_at from musie.devices where id = ${deviceId}`;
    if (row?.friend_code) {
      return { code: row.friend_code, name: row.display_name, avatarAt: row.avatar_at ? Math.floor(new Date(row.avatar_at).getTime() / 1000) : null };
    }
    try {
      await sql`update musie.devices set friend_code = ${newFriendCode()} where id = ${deviceId} and friend_code is null`;
    } catch (e) {
      // Someone else has that code: roll again.
      if ((e as { code?: string }).code !== "23505") throw e;
    }
  }
  throw new HttpError(500, "Couldn't make a friend code. Try again.");
}

async function route(req: Request): Promise<Response> {
  const path = new URL(req.url).pathname.replace(/^.*\/musie-friends/, "") || "/";
  const method = req.method;
  const body: Record<string, unknown> = method === "POST" ? await req.json().catch(() => ({})) : {};
  if (method === "GET" && path === "/health") return json({ ok: true });

  const deviceId = await authenticate(req);

  if (method === "GET" && path === "/friends/me") return json(await profile(deviceId));

  if (method === "POST" && path === "/friends/me") {
    const name = cleanText(body.name, 24);
    await sql`update musie.devices set display_name = ${name || null} where id = ${deviceId}`;
    return json(await profile(deviceId));
  }

  if (method === "POST" && path === "/friends/me/avatar") {
    const bytes = decodeAvatar(body.avatar);
    if (bytes === undefined) throw new HttpError(400, "That photo couldn't be used. Try another.");
    const encoded = bytes ? body.avatar as string : null;
    await sql`update musie.devices set avatar = ${encoded}, avatar_at = ${bytes ? new Date() : null} where id = ${deviceId}`;
    return json(await profile(deviceId));
  }

  // A friend's photo (or your own), as a JPEG. Only people who are friends can see it.
  const avatarMatch = path.match(/^\/friends\/([0-9a-f-]{36})\/avatar$/i);
  if (method === "GET" && avatarMatch) {
    const id = avatarMatch[1];
    if (!UUID.test(id)) throw new HttpError(400, "Bad friend id.");
    const [row] = id === deviceId
      ? await sql`select avatar from musie.devices where id = ${id}`
      : await sql`select d.avatar from musie.friends f join musie.devices d on d.id = f.friend_id
                  where f.device_id = ${deviceId} and f.friend_id = ${id}`;
    if (!row?.avatar) throw new HttpError(404, "No photo.");
    const bytes = Uint8Array.from(atob(row.avatar as string), (c) => c.charCodeAt(0));
    return new Response(bytes, { headers: { "Content-Type": "image/jpeg", "Cache-Control": "private, max-age=86400" } });
  }

  if (method === "GET" && path === "/friends") {
    const rows = await sql`select d.id, d.display_name, d.now_playing, d.now_playing_at, d.avatar_at
                           from musie.friends f join musie.devices d on d.id = f.friend_id
                           where f.device_id = ${deviceId} order by d.now_playing_at desc nulls last limit 100`;
    return json({ friends: rows.map((r) => friendDTO(r as unknown as FriendRow)) });
  }

  if (method === "POST" && path === "/friends") {
    if (!addLimiter.allow(deviceId)) throw new HttpError(429, "Too many tries. Wait a little and try again.");
    const code = normalizeFriendCode(body.code);
    if (!code) throw new HttpError(400, "Codes are six letters and numbers.");
    const [friend] = await sql`select id, display_name, now_playing, now_playing_at, avatar_at from musie.devices where friend_code = ${code}`;
    if (!friend) throw new HttpError(404, "No one has that code. Check it and try again.");
    if (friend.id === deviceId) throw new HttpError(400, "That's your own code.");
    // Both ways: whoever adds, both see each other.
    await sql`insert into musie.friends (device_id, friend_id) values (${deviceId}, ${friend.id}), (${friend.id}, ${deviceId}) on conflict do nothing`;
    return json({ friend: friendDTO(friend as unknown as FriendRow) });
  }

  if (method === "DELETE" && path.startsWith("/friends/")) {
    const id = path.slice("/friends/".length);
    if (!UUID.test(id)) throw new HttpError(400, "Bad friend id.");
    await sql`delete from musie.friends where (device_id = ${deviceId} and friend_id = ${id}) or (device_id = ${id} and friend_id = ${deviceId})`;
    return json({ ok: true });
  }

  if (method === "POST" && path === "/now-playing") {
    const np = cleanNowPlaying(body);
    // deno-lint-ignore no-explicit-any
    await sql`update musie.devices set now_playing = ${np ? sql.json(np as any) : null}, now_playing_at = ${np ? new Date() : null} where id = ${deviceId}`;
    return json({ ok: true });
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
