import { createFileRoute } from "@tanstack/react-router";
import { useEffect, useState } from "react";

import { MusieApp } from "@/musie/MusieApp";

export const Route = createFileRoute("/")({
  head: () => ({
    meta: [
      { title: "Musie — music for every mood" },
      {
        name: "description",
        content:
          "A click-wheel music player: search songs, play mood playlists and see what friends are listening to.",
      },
      { property: "og:title", content: "Musie" },
      { property: "og:description", content: "A click-wheel music player for every mood." },
    ],
  }),
  component: Index,
});

function Index() {
  // The player needs the browser (YouTube, localStorage), so render it after hydration.
  const [mounted, setMounted] = useState(false);
  useEffect(() => setMounted(true), []);
  return (
    <>
      <div className="edge-top" aria-hidden="true" />
      {mounted ? <MusieApp /> : <div style={{ minHeight: "100dvh" }} />}
      <div className="edge-bottom" aria-hidden="true" />
    </>
  );
}
