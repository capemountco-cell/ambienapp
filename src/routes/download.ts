import { createFileRoute } from "@tanstack/react-router";

// The Musie iOS workflow replaces this file on every build of main, so /download always
// starts the newest .ipa straight away, with no GitHub sign-in.
const LATEST_IPA =
  "https://github.com/capemountco-cell/ambienapp/releases/download/ipa-latest/Musie.ipa";

export const Route = createFileRoute("/download")({
  server: {
    handlers: {
      GET: () =>
        new Response(null, {
          status: 302,
          headers: { location: LATEST_IPA, "cache-control": "no-store" },
        }),
    },
  },
});
