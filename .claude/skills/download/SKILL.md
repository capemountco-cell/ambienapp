---
name: download
description: Hand the user the newest Musie .ipa right away. Use when the user types /download or asks for the latest IPA or iOS build.
---

Give the user the newest Musie iOS build, straight away and with nothing else first.

1. Reply with the direct link, which always serves the newest build of main:
   https://github.com/capemountco-cell/ambienapp/releases/download/ipa-latest/Musie.ipa
   (The same file is at https://ambienapp.lovable.app/download.)
2. Also send the file itself, so it appears as a download card:
   ```bash
   d=$(mktemp -d) && curl -fsSL -o "$d/Musie.ipa" https://github.com/capemountco-cell/ambienapp/releases/download/ipa-latest/Musie.ipa && ls -la "$d/Musie.ipa"
   ```
   Then send `$d/Musie.ipa` with SendUserFile, with `display: "attach"`.
3. Say which commit it was built from, in one line:
   `gh api repos/capemountco-cell/ambienapp/releases/tags/ipa-latest --jq .body`

If the release does not exist yet, fall back to the IPA artifact of the newest successful "Musie iOS" run on main, linked as
`https://github.com/capemountco-cell/ambienapp/actions/runs/<run_id>/artifacts/<artifact_id>`.
