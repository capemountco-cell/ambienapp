import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ChevronRight, Heart, Loader2, Search } from "lucide-react";

import { ClickWheel } from "./ClickWheel";
import { MIX_IDEAS, MOODS } from "./moods";
import { useYouTube } from "./useYouTube";
import {
  ago,
  api,
  formatDuration,
  thumb,
  type Friend,
  type FriendProfile,
  type Health,
  type InspiredSong,
  type MoodPlaylist,
  type Pick,
  type PlaylistDetail,
  type PlaylistSummary,
  type SearchResponse,
  type Track,
} from "./api";
import "./musie.css";

type Screen =
  | { kind: "main" }
  | { kind: "search" }
  | { kind: "results"; r: SearchResponse }
  | { kind: "now" }
  | { kind: "moods" }
  | { kind: "mood"; id: string }
  | { kind: "playlists" }
  | { kind: "mixes" }
  | { kind: "playlist"; p: PlaylistDetail }
  | { kind: "liked" }
  | { kind: "history" }
  | { kind: "friends" }
  | { kind: "addFriend" }
  | { kind: "friendName" }
  | { kind: "settings" };

type Trailing = "chevron" | "spinner" | "heart" | { text: string };
type Row = {
  id: string;
  title: string;
  subtitle?: string | undefined;
  trailing?: Trailing | undefined;
  art?: string | null | undefined;
  round?: boolean | undefined;
  dim?: boolean | undefined;
  icon?: "search" | undefined;
  field?: string | undefined; // placeholder: this row is a text field
  action?: (() => void) | undefined;
};

/** One song in the play queue. Mood songs have no video until they're played. */
type Item = {
  title: string;
  artist: string;
  art?: string | null | undefined;
  videoId?: string | null | undefined;
  pick?: Pick | undefined;
  mood?: string | undefined;
};

const fromPick = (p: Pick): Item => ({ title: p.track.title, artist: p.track.channel, art: thumb(p.track), videoId: p.track.videoId, pick: p });
const fromTrack = (t: Track): Item => fromPick({ track: t });
const fromSong = (s: InspiredSong, mood?: string): Item => ({ title: s.title, artist: s.artist, art: s.artworkUrl, videoId: s.videoId, mood });

function title(s: Screen, moodList: Record<string, MoodPlaylist>): string {
  switch (s.kind) {
    case "main": return "Musie";
    case "search": return "Search";
    case "results": return s.r.playlistName;
    case "now": return "Now Playing";
    case "moods": return "Mood";
    case "mood": return moodList[s.id]?.name ?? MOODS.find((m) => m.id === s.id)?.name ?? "Mood";
    case "playlists": return "Playlists";
    case "mixes": return "New Playlist";
    case "playlist": return s.p.name;
    case "liked": return "Liked Songs";
    case "history": return "History";
    case "friends": return "Friends";
    case "addFriend": return "Add a Friend";
    case "friendName": return "Your Name";
    case "settings": return "Settings";
  }
}

export function MusieApp() {
  const [stack, setStack] = useState<Screen[]>([{ kind: "main" }]);
  const [selected, setSelected] = useState<number[]>([0]);
  const [text, setText] = useState("");
  const [busy, setBusy] = useState<string | null>(null);
  const [toast, setToast] = useState<string | null>(null);

  const [queue, setQueue] = useState<Item[]>([]);
  const [index, setIndex] = useState(0);
  const [liked, setLiked] = useState<Set<string>>(new Set());
  const [likes, setLikes] = useState<Track[] | null>(null);
  const [history, setHistory] = useState<Track[] | null>(null);
  const [trending, setTrending] = useState<Pick[] | null>(null);
  const [playlists, setPlaylists] = useState<PlaylistSummary[] | null>(null);
  const [moodLists, setMoodLists] = useState<Record<string, MoodPlaylist>>({});
  const [moodErrors, setMoodErrors] = useState<Record<string, string>>({});
  const [friends, setFriends] = useState<Friend[] | null>(null);
  const [me, setMe] = useState<FriendProfile | null>(null);
  const [health, setHealth] = useState<Health | null>(null);
  const [showVideo, setShowVideo] = useState(true);
  const [confirmDelete, setConfirmDelete] = useState<string | null>(null);

  const screen = stack[stack.length - 1]!;
  const sel = selected[selected.length - 1] ?? 0;
  const current = queue[index] as Item | undefined;

  const flash = useCallback((m: string) => {
    setToast(m);
    setTimeout(() => setToast((t) => (t === m ? null : t)), 3500);
  }, []);
  const fail = useCallback((e: unknown) => flash(e instanceof Error ? e.message : "Something went wrong."), [flash]);

  // ---------- Navigation ----------
  const push = useCallback((s: Screen) => {
    setStack((st) => [...st, s]);
    setSelected((sl) => [...sl, 0]);
    setText("");
    setConfirmDelete(null);
  }, []);
  const pop = useCallback(() => {
    setStack((st) => (st.length > 1 ? st.slice(0, -1) : st));
    setSelected((sl) => (sl.length > 1 ? sl.slice(0, -1) : sl));
    setText("");
    setConfirmDelete(null);
  }, []);
  const replaceTop = useCallback((s: Screen) => setStack((st) => [...st.slice(0, -1), s]), []);

  // ---------- Player ----------
  const host = useRef<HTMLDivElement>(null);
  const playedAt = useRef(0);
  const advance = useRef<(reason: "ended" | "skip" | "error") => void>(() => {});
  const yt = useYouTube(host, { onEnded: () => advance.current("ended"), onError: () => advance.current("error") });

  const startItem = useCallback(
    async (items: Item[], i: number, misses = 0): Promise<void> => {
      if (i >= items.length || misses > 6) return;
      let list = items;
      let item = list[i]!;
      if (!item.videoId) {
        // Find official videos for this song and the next three in one go.
        setBusy("Finding the video…");
        try {
          const ahead = list.slice(i, i + 4).filter((x) => !x.videoId);
          const found = await api.playInspired(ahead.map((x) => ({ title: x.title, artist: x.artist })));
          const key = (a: string, b: string) => `${a}|${b}`.toLowerCase();
          const missing = new Set(found.missing.map((m) => key(m.title, m.artist)));
          let k = 0;
          list = list.map((x, j) => {
            if (j < i || j >= i + 4 || x.videoId || missing.has(key(x.title, x.artist))) return x;
            const p = found.picks[k++];
            return p ? { ...x, videoId: p.track.videoId, pick: p, art: x.art ?? thumb(p.track) } : x;
          });
        } catch (e) {
          fail(e);
        } finally {
          setBusy(null);
        }
        item = list[i]!;
        setQueue(list);
        if (!item.videoId) return startItem(list, i + 1, misses + 1);
      }
      setQueue(list);
      setIndex(i);
      playedAt.current = Date.now();
      await yt.load(item.videoId!);
      const pick = item.pick ?? { track: { videoId: item.videoId!, title: item.title, channel: item.artist } };
      api.logPlay(pick, pick.scorecard?.query);
      api.shareNowPlaying({ videoId: item.videoId!, title: item.title, artist: item.artist, artworkUrl: item.art, playing: true, duration: 0 });
    },
    [yt, fail],
  );

  const play = useCallback(
    (items: Item[], i: number) => {
      if (items.length === 0) return;
      push({ kind: "now" });
      void startItem(items, i);
    },
    [push, startItem],
  );

  advance.current = (reason) => {
    const item = queue[index];
    if (item?.mood) {
      const quick = Date.now() - playedAt.current < 30_000;
      if (reason === "ended") api.moodFeedback(item.mood, item.title, item.artist, "played");
      if (reason === "skip" && quick) api.moodFeedback(item.mood, item.title, item.artist, "skipped");
    }
    if (index + 1 < queue.length) void startItem(queue, index + 1, reason === "error" ? 1 : 0);
  };

  useEffect(() => {
    if (current?.videoId)
      api.shareNowPlaying({ videoId: current.videoId, title: current.title, artist: current.artist, artworkUrl: current.art, playing: yt.playing, duration: yt.duration });
    // Only when play/pause flips; the song change is shared in startItem.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [yt.playing]);

  const toggleLike = useCallback(
    async (item: Item | undefined) => {
      if (!item?.videoId) return;
      const id = item.videoId;
      const now = !liked.has(id);
      setLiked((s) => {
        const n = new Set(s);
        if (now) n.add(id);
        else n.delete(id);
        return n;
      });
      setLikes(null);
      if (now && item.mood) api.moodFeedback(item.mood, item.title, item.artist, "liked");
      try {
        await api.setLiked(now, id);
      } catch (e) {
        fail(e);
      }
    },
    [liked, fail],
  );

  // ---------- Loading ----------
  useEffect(() => {
    api.likes().then((items) => {
      setLiked(new Set(items.map((i) => i.track.videoId)));
      setLikes(items.map((i) => i.track));
    }).catch(() => undefined);
    api.health().then(setHealth).catch(() => undefined);
  }, []);

  useEffect(() => {
    const k = screen.kind;
    if (k === "search" && !trending) api.trending().then(setTrending).catch(() => setTrending([]));
    if (k === "playlists") api.playlists().then(setPlaylists).catch(fail);
    if (k === "liked") api.likes().then((i) => setLikes(i.map((x) => x.track))).catch(fail);
    if (k === "history") api.history().then((i) => setHistory(i.map((x) => x.track))).catch(fail);
    if (k === "friends") {
      api.friends().then(setFriends).catch(fail);
      api.friendProfile().then(setMe).catch(() => undefined);
    }
    if (k === "mood" && !moodLists[screen.id]) loadMood(screen.id, false);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [stack]);

  useEffect(() => {
    if (screen.kind !== "friends") return;
    const t = setInterval(() => api.friends().then(setFriends).catch(() => undefined), 20_000);
    return () => clearInterval(t);
  }, [screen.kind]);

  const loadMood = (id: string, fresh: boolean) => {
    setBusy(fresh ? "Picking new songs…" : "Picking songs for this mood…");
    setMoodErrors(({ [id]: _, ...rest }) => rest);
    api
      .moodPlaylist(id, fresh)
      .then((l) => setMoodLists((m) => ({ ...m, [id]: l })))
      .catch((e: unknown) => {
        const message = e instanceof Error ? e.message : "Couldn't pick songs right now.";
        if (moodLists[id]) fail(e);
        else setMoodErrors((m) => ({ ...m, [id]: message }));
      })
      .finally(() => setBusy(null));
  };

  // ---------- Actions ----------
  const runSearch = async (q: string) => {
    if (q.trim().length < 2) return;
    setBusy(`Finding “${q}”…`);
    try {
      push({ kind: "results", r: await api.songs(q.trim()) });
    } catch (e) {
      fail(e);
    } finally {
      setBusy(null);
    }
  };
  const generate = async (mood: string | null) => {
    setBusy(mood ? `Building “${mood}”…` : "Building a mix from your likes…");
    try {
      const p = await api.generatePlaylist(mood);
      setPlaylists(null);
      if (screen.kind === "mixes") replaceTop({ kind: "playlist", p });
      else push({ kind: "playlist", p });
    } catch (e) {
      fail(e);
    } finally {
      setBusy(null);
    }
  };
  const openPlaylist = async (id: string) => {
    setBusy("Opening…");
    try {
      push({ kind: "playlist", p: await api.playlist(id) });
    } catch (e) {
      fail(e);
    } finally {
      setBusy(null);
    }
  };
  const savePlaylist = async (r: SearchResponse) => {
    try {
      await api.createPlaylist(r.playlistName, r.query, r.interpretation, r.picks);
      setPlaylists(null);
      flash(`Saved “${r.playlistName}”`);
    } catch (e) {
      fail(e);
    }
  };
  const deletePlaylist = async (p: PlaylistDetail) => {
    if (confirmDelete !== p.id) return setConfirmDelete(p.id);
    try {
      await api.deletePlaylist(p.id);
      setPlaylists(null);
      pop();
    } catch (e) {
      fail(e);
    }
  };
  const submitText = async () => {
    const t = text.trim();
    if (screen.kind === "search") return runSearch(t);
    if (screen.kind === "mixes" && t) return generate(t);
    if (screen.kind === "addFriend" && t) {
      try {
        const f = await api.addFriend(t);
        setFriends((fs) => [f, ...(fs ?? []).filter((x) => x.id !== f.id)]);
        pop();
      } catch (e) {
        fail(e);
      }
    }
    if (screen.kind === "friendName" && t) {
      try {
        setMe(await api.setFriendName(t));
        pop();
      } catch (e) {
        fail(e);
      }
    }
  };

  // ---------- Rows ----------
  const songRows = (items: Item[], prefix: string): Row[] =>
    items.map((it, i) => ({
      id: `${prefix}-${i}`,
      title: it.title,
      subtitle: it.artist,
      art: it.art,
      trailing: current && it.videoId && current.videoId === it.videoId ? { text: "♪" } : it.videoId && liked.has(it.videoId) ? "heart" : undefined,
      action: () => play(items, i),
    }));

  const rows: Row[] = useMemo(() => {
    const loading = (t: string): Row => ({ id: "loading", title: t, trailing: "spinner" });
    switch (screen.kind) {
      case "main": {
        const r: Row[] = [];
        if (current) r.push({ id: "now", title: "Now Playing", subtitle: `${current.title} · ${current.artist}`, trailing: "chevron", action: () => push({ kind: "now" }) });
        r.push(
          { id: "search", title: "Search", icon: "search", action: () => push({ kind: "search" }) },
          { id: "playlists", title: "Playlists", trailing: "chevron", action: () => push({ kind: "playlists" }) },
          { id: "moods", title: "Mood", subtitle: "Your likes, picked for a mood", trailing: "chevron", action: () => push({ kind: "moods" }) },
          { id: "liked", title: "Liked Songs", trailing: "chevron", action: () => push({ kind: "liked" }) },
          { id: "history", title: "History", trailing: "chevron", action: () => push({ kind: "history" }) },
          { id: "friends", title: "Friends", trailing: "chevron", action: () => push({ kind: "friends" }) },
          { id: "settings", title: "Settings", trailing: "chevron", action: () => push({ kind: "settings" }) },
        );
        return r;
      }
      case "search": {
        const r: Row[] = [{ id: "field", title: "", field: "Song, artist or lyric" }];
        if (busy) r.push(loading(busy));
        if (!trending) r.push(loading("Loading what's popular…"));
        else r.push(...songRows(trending.map(fromPick), "trend").map((row, i) => ({ ...row, subtitle: `Trending #${i + 1} · ${trending[i]!.track.channel}` })));
        return r;
      }
      case "results": {
        const r = screen.r;
        if (r.picks.length === 0) return [{ id: "none", title: "No matching songs", subtitle: "Musie only shows songs that really match" }];
        const items = r.picks.map(fromPick);
        return [
          { id: "playall", title: "Play All", subtitle: r.interpretation || undefined, trailing: "chevron", action: () => play(items, 0) },
          { id: "save", title: "Save as Playlist", subtitle: `“${r.playlistName}”`, trailing: "chevron", action: () => void savePlaylist(r) },
          ...songRows(items, "song"),
        ];
      }
      case "now":
        return [];
      case "moods":
        return MOODS.map((m) => ({ id: m.id, title: m.name, subtitle: m.tagline, trailing: "chevron" as const, art: `grad:${m.top}:${m.bottom}`, action: () => push({ kind: "mood", id: m.id }) }));
      case "mood": {
        const list = moodLists[screen.id];
        if (!list && moodErrors[screen.id])
          return [
            { id: "error", title: moodErrors[screen.id]!, subtitle: "Press to try again", action: () => loadMood(screen.id, false) },
            { id: "search", title: "Search for Songs to Like", trailing: "chevron", action: () => push({ kind: "search" }) },
          ];
        if (!list) return [loading(busy ?? "Picking songs for this mood…")];
        const items = list.songs.map((s) => fromSong(s, screen.id));
        return [
          { id: "playall", title: "Play All", subtitle: list.brief, trailing: "chevron", action: () => play(items, 0) },
          busy ? loading(busy) : { id: "fresh", title: "New Picks", subtitle: list.tunedBy ? `Tuned by ${list.tunedBy} of your plays` : "Different songs for this mood", trailing: "chevron", action: () => loadMood(screen.id, true) },
          ...songRows(items, "mood"),
        ];
      }
      case "playlists": {
        const r: Row[] = [
          { id: "new", title: "New Playlist from a Mood", trailing: "chevron", action: () => push({ kind: "mixes" }) },
          busy ? loading(busy) : { id: "auto", title: "Auto Playlist from My Likes", subtitle: "Musie builds one from what you love", trailing: "chevron", action: () => void generate(null) },
        ];
        if (!playlists) r.push(loading("Loading playlists…"));
        else r.push(...playlists.map((p) => ({ id: p.id, title: p.name, subtitle: `${p.trackCount} songs${p.mood ? ` · ${p.mood}` : ""}`, trailing: "chevron" as const, action: () => void openPlaylist(p.id) })));
        return r;
      }
      case "mixes": {
        const r: Row[] = [{ id: "field", title: "", field: "Describe a mood or a moment" }];
        if (busy) r.push(loading(busy));
        else r.push(...MIX_IDEAS.map((m) => ({ id: m, title: m, subtitle: "Generate this playlist", trailing: "chevron" as const, action: () => void generate(m) })));
        return r;
      }
      case "playlist": {
        const p = screen.p;
        // Songs of an AI playlist teach the next ones ("mix" feedback): plays, skips and likes.
        const items = p.items.map((x) => (p.isGenerated ? { ...fromPick(x), mood: "mix" } : fromPick(x)));
        return [
          { id: "playall", title: "Play All", subtitle: p.description || undefined, trailing: "chevron", action: () => play(items, 0) },
          ...songRows(items, "pl"),
          { id: "delete", title: confirmDelete === p.id ? "Press again to delete" : "Delete Playlist", action: () => void deletePlaylist(p) },
        ];
      }
      case "liked":
        if (!likes) return [loading("Loading…")];
        if (likes.length === 0) return [{ id: "empty", title: "No liked songs yet", subtitle: "Press the centre button on Now Playing to like a song" }];
        return songRows(likes.map(fromTrack), "like");
      case "history":
        if (!history) return [loading("Loading…")];
        if (history.length === 0) return [{ id: "empty", title: "Nothing played yet", subtitle: "Songs you play show up here" }];
        return songRows(history.map(fromTrack), "hist");
      case "friends": {
        const r: Row[] = [
          { id: "code", title: me ? `Your code: ${me.code}` : "Your code…", subtitle: "Friends add you with it in Musie", action: () => me && navigator.clipboard?.writeText(me.code).then(() => flash("Code copied")) },
          { id: "name", title: "Your Name", subtitle: me?.name || "Shown to friends", trailing: "chevron", action: () => push({ kind: "friendName" }) },
          { id: "add", title: "Add a Friend", trailing: "chevron", action: () => push({ kind: "addFriend" }) },
        ];
        if (!friends) r.push(loading("Loading friends…"));
        else
          r.push(
            ...friends.map((f) => {
              const np = f.nowPlaying;
              const name = f.name?.trim() || "Friend";
              return {
                id: f.id,
                title: name,
                subtitle: np ? `${f.live ? "▶ " : ""}${np.title} · ${np.artist}${f.updatedAt && !f.live ? ` · ${ago(f.updatedAt)}` : ""}` : "Nothing played yet",
                art: np?.artworkUrl ?? (np ? `https://i.ytimg.com/vi/${np.videoId}/hqdefault.jpg` : `initial:${name[0]!.toUpperCase()}`),
                round: true,
                dim: !f.live,
                trailing: np ? ("chevron" as const) : undefined,
                action: np ? () => play([{ title: np.title, artist: np.artist, art: np.artworkUrl, videoId: np.videoId }], 0) : undefined,
              };
            }),
          );
        return r;
      }
      case "addFriend":
        return [{ id: "field", title: "", field: "Their six-character code" }];
      case "friendName":
        return [{ id: "field", title: "", field: me?.name || "Your name" }];
      case "settings":
        return [
          { id: "video", title: "Show Video", subtitle: "Off shows the album cover instead", trailing: { text: showVideo ? "On" : "Off" }, action: () => setShowVideo((v) => !v) },
          {
            id: "server",
            title: "Server",
            subtitle: !health ? "Checking…" : !health.ok || !health.database ? "Server offline" : !health.openai || !health.youtube ? "Missing keys" : "All systems go",
            trailing: { text: "Refresh" },
            action: () => {
              setHealth(null);
              api.health().then(setHealth).catch(() => undefined);
            },
          },
          { id: "about", title: "About Musie", subtitle: "Music from YouTube · every pick scored for relevance" },
        ];
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [screen, busy, trending, playlists, moodLists, moodErrors, likes, history, friends, me, liked, current, confirmDelete, showVideo, health]);

  // ---------- Input ----------
  const move = useCallback(
    (d: number) => {
      if (screen.kind === "now") return yt.seekBy(d * 5);
      setSelected((sl) => {
        const n = [...sl];
        n[n.length - 1] = Math.max(0, Math.min(rows.length - 1, (n[n.length - 1] ?? 0) + d));
        return n;
      });
    },
    [rows.length, screen.kind, yt],
  );
  const select = useCallback(() => {
    if (screen.kind === "now") return void toggleLike(current);
    const row = rows[sel];
    if (row?.field) return void submitText();
    row?.action?.();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [rows, sel, screen.kind, current, toggleLike, text]);
  const prev = useCallback(() => {
    if (yt.time > 3 || index === 0) yt.restart();
    else void startItem(queue, index - 1);
  }, [yt, index, queue, startItem]);
  const next = useCallback(() => advance.current("skip"), []);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const typing = (e.target as HTMLElement)?.tagName === "INPUT";
      let handled = true;
      if (e.key === "ArrowDown") move(1);
      else if (e.key === "ArrowUp") move(-1);
      else if (e.key === "Enter" && !typing) select();
      else if (e.key === "Escape" || (!typing && (e.key === "Backspace" || e.key === "ArrowLeft"))) pop();
      else if (e.key === " " && !typing) yt.toggle();
      else handled = false;
      if (handled) e.preventDefault();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [move, select, pop, yt]);

  // Keep the selected row in view.
  const listRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    listRef.current?.querySelector<HTMLElement>(`[data-row="${sel}"]`)?.scrollIntoView({ block: "nearest" });
    if (rows[sel]?.field) listRef.current?.querySelector("input")?.focus();
  }, [sel, rows]);

  const wheelAcc = useRef(0);
  const onWheel = (e: React.WheelEvent) => {
    wheelAcc.current += e.deltaY;
    while (Math.abs(wheelAcc.current) >= 40) {
      const s = Math.sign(wheelAcc.current);
      move(s);
      wheelAcc.current -= s * 40;
    }
  };

  const isNow = screen.kind === "now";
  const videoVisible = isNow && showVideo && !!current?.videoId;

  return (
    <div className="mw-page">
      <div className="mw-player">
        <div className="mw-screen" onWheel={onWheel}>
          <div className="mw-titlebar">
            {screen.kind === "main" && current ? (
              <>
                {current.art ? <img className="mw-bar-art" src={current.art} alt="" /> : <span className="mw-bar-art" />}
                <span className="mw-title">
                  <b>{current.title}</b> · {current.artist}
                </span>
              </>
            ) : (
              <>
                <span className="mw-bar-art mw-bar-blank" />
                <span className="mw-title">
                  <b>{title(screen, moodLists)}</b>
                </span>
              </>
            )}
            <span className="mw-play-ind" aria-label={yt.playing ? "Playing" : current ? "Paused" : undefined}>
              {current &&
                (yt.playing ? (
                  <svg width="12" height="14" viewBox="0 0 12 14" aria-hidden="true">
                    <rect x="1" y="1" width="3.5" height="12" />
                    <rect x="7.5" y="1" width="3.5" height="12" />
                  </svg>
                ) : (
                  <svg width="12" height="14" viewBox="0 0 12 14" aria-hidden="true">
                    <path d="M1 1l10 6-10 6z" />
                  </svg>
                ))}
            </span>
          </div>

          <div className={videoVisible ? "mw-video" : "mw-video mw-video-hidden"} ref={host} />

          {isNow ? (
            <NowPlaying item={current} index={index} count={queue.length} time={yt.time} duration={yt.duration} liked={!!current?.videoId && liked.has(current.videoId)} video={videoVisible} busy={busy} />
          ) : (
            <div className="mw-list" ref={listRef}>
              {rows.map((r, i) => (
                <RowView
                  key={r.id}
                  row={r}
                  index={i}
                  selected={i === sel}
                  text={text}
                  setText={setText}
                  onSubmit={() => void submitText()}
                  onClick={() => {
                    setSelected((sl) => [...sl.slice(0, -1), i]);
                    if (!r.field) r.action?.();
                  }}
                />
              ))}
            </div>
          )}
          {toast && <div className="mw-toast">{toast}</div>}
        </div>

        <ClickWheel onScroll={move} onMenu={pop} onPrev={prev} onNext={next} onPlayPause={yt.toggle} onSelect={select} />
      </div>
          </div>
  );
}

function Art({ src, round }: { src?: string | null | undefined; round?: boolean | undefined }) {
  const cls = round ? "mw-art mw-round" : "mw-art";
  if (src?.startsWith("grad:")) {
    const [, a, b] = src.split(":");
    return <div className={cls} style={{ background: `linear-gradient(160deg, ${a}, ${b})` }} />;
  }
  if (src?.startsWith("initial:")) return <div className={`${cls} mw-initial`}>{src.slice(8)}</div>;
  return src ? <img className={cls} src={src} alt="" loading="lazy" /> : null;
}

function RowView(p: { row: Row; index: number; selected: boolean; text: string; setText: (t: string) => void; onSubmit: () => void; onClick: () => void }) {
  const { row } = p;
  if (row.field !== undefined)
    return (
      <div data-row={p.index} data-id={row.id} className={p.selected ? "mw-row mw-field mw-sel" : "mw-row mw-field"} onClick={p.onClick}>
        <input
          value={p.text}
          placeholder={row.field}
          onChange={(e) => p.setText(e.target.value)}
          onKeyDown={(e) => e.key === "Enter" && p.onSubmit()}
        />
      </div>
    );
  return (
    <div data-row={p.index} data-id={row.id} className={`mw-row${p.selected ? " mw-sel" : ""}${row.dim ? " mw-dim" : ""}`} onClick={p.onClick}>
      {row.icon === "search" && <Search size={22} strokeWidth={2.2} className="mw-icon" />}
      {row.art !== undefined && <Art src={row.art} round={row.round} />}
      <div className="mw-text">
        <div className="mw-row-title">{row.title}</div>
        {row.subtitle && <div className="mw-row-sub">{row.subtitle}</div>}
      </div>
      <span className="mw-trailing">
        {row.trailing === "chevron" && <ChevronRight size={16} />}
        {row.trailing === "spinner" && <Loader2 size={16} className="mw-spin" />}
        {row.trailing === "heart" && <Heart size={14} fill="currentColor" />}
        {typeof row.trailing === "object" && row.trailing.text}
      </span>
    </div>
  );
}

function NowPlaying(p: { item?: Item | undefined; index: number; count: number; time: number; duration: number; liked: boolean; video: boolean; busy: string | null }) {
  if (!p.item) return <div className="mw-now-empty">{p.busy ?? "Nothing playing"}</div>;
  const pct = p.duration > 0 ? Math.min(100, (p.time / p.duration) * 100) : 0;
  return (
    <div className="mw-now">
      {!p.video && <div className="mw-cover">{p.item.art ? <img src={p.item.art} alt="" /> : <div className="mw-cover-blank">♪</div>}</div>}
      <div className={p.video ? "mw-now-meta mw-now-meta-video" : "mw-now-meta"}>
        <div className="mw-now-count">{p.index + 1} of {p.count}</div>
        <div className="mw-now-title">{p.item.title}</div>
        <div className="mw-now-artist">{p.item.artist}</div>
        <div className="mw-progress"><div style={{ width: `${pct}%` }} /></div>
        <div className="mw-times">
          <span>{formatDuration(p.time)}</span>
          <span className={p.liked ? "mw-liked" : ""}>{p.liked ? "♥ Liked" : "Centre to like"}</span>
          <span>-{formatDuration(Math.max(0, p.duration - p.time))}</span>
        </div>
        {p.busy && <div className="mw-now-busy">{p.busy}</div>}
      </div>
    </div>
  );
}
