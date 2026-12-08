import { useCallback, useEffect, useRef, useState } from "react";

// A thin wrapper over the YouTube IFrame Player API: one player, mounted in a div the caller owns.

type YTPlayer = {
  loadVideoById(id: string): void;
  playVideo(): void;
  pauseVideo(): void;
  seekTo(s: number, allow: boolean): void;
  getCurrentTime(): number;
  getDuration(): number;
  getPlayerState(): number;
  destroy(): void;
};
declare global {
  interface Window {
    YT?: { Player: new (el: HTMLElement, opts: unknown) => YTPlayer };
    onYouTubeIframeAPIReady?: () => void;
  }
}

let apiPromise: Promise<void> | null = null;
function loadAPI(): Promise<void> {
  if (window.YT?.Player) return Promise.resolve();
  apiPromise ??= new Promise((resolve) => {
    const prev = window.onYouTubeIframeAPIReady;
    window.onYouTubeIframeAPIReady = () => {
      prev?.();
      resolve();
    };
    const s = document.createElement("script");
    s.src = "https://www.youtube.com/iframe_api";
    document.head.appendChild(s);
  });
  return apiPromise;
}

export type PlayerEvents = { onEnded: () => void; onError: () => void };

export function useYouTube(host: React.RefObject<HTMLDivElement | null>, events: PlayerEvents) {
  const player = useRef<YTPlayer | null>(null);
  const ready = useRef<Promise<YTPlayer> | null>(null);
  const eventsRef = useRef(events);
  eventsRef.current = events;
  const [playing, setPlaying] = useState(false);
  const [time, setTime] = useState(0);
  const [duration, setDuration] = useState(0);

  const ensure = useCallback((): Promise<YTPlayer> => {
    ready.current ??= loadAPI().then(
      () =>
        new Promise<YTPlayer>((resolve) => {
          const el = document.createElement("div");
          host.current!.appendChild(el);
          const p = new window.YT!.Player(el, {
            width: "100%",
            height: "100%",
            playerVars: { autoplay: 1, controls: 0, disablekb: 1, modestbranding: 1, playsinline: 1, rel: 0, iv_load_policy: 3 },
            events: {
              onReady: () => {
                player.current = p;
                resolve(p);
              },
              onStateChange: (e: { data: number }) => {
                setPlaying(e.data === 1 || e.data === 3);
                if (e.data === 0) eventsRef.current.onEnded();
              },
              onError: () => eventsRef.current.onError(),
            },
          });
        }),
    );
    return ready.current;
  }, [host]);

  useEffect(() => {
    const t = setInterval(() => {
      const p = player.current;
      if (!p) return;
      setTime(p.getCurrentTime() || 0);
      setDuration(p.getDuration() || 0);
    }, 500);
    return () => clearInterval(t);
  }, []);

  return {
    playing,
    time,
    duration,
    load: useCallback(
      async (videoId: string) => {
        setTime(0);
        setDuration(0);
        (await ensure()).loadVideoById(videoId);
      },
      [ensure],
    ),
    toggle: useCallback(() => {
      const p = player.current;
      if (!p) return;
      if (p.getPlayerState() === 1) p.pauseVideo();
      else p.playVideo();
    }, []),
    pause: useCallback(() => player.current?.pauseVideo(), []),
    seekBy: useCallback((s: number) => {
      const p = player.current;
      if (p) p.seekTo(Math.max(0, p.getCurrentTime() + s), true);
    }, []),
    restart: useCallback(() => player.current?.seekTo(0, true), []),
  };
}
