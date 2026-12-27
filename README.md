# Strata Monitor

A Caelestia desktop widget that keeps an eye on your local Strata inference
server, right on the desktop: a ring for the context fill, a glyph for what
the model is doing, tokens per second and cache statistics — in a small card
you can drag anywhere.

<!-- TODO: add a screenshot here (screenshots/card.png) before opening the PR. -->

## What it shows

- **Context ring** — the current (or last) prompt's tokens against the model's
  context limit, drawn as a round bar that fills like a battery does, e.g.
  `35.8% · 187.7K / 512.0K` beside it. The ring turns to the warning colour
  past 85% (tweak `fullBarAt`).
- **State glyph in the ring** — `hourglass_empty` while the model waits,
  `download` while it reads the prompt in, `edit` while it writes tokens,
  `sync` while connecting, `error` when the server is stopped or rejected the
  key. Green while idle, the theme accent while working, amber when the
  context runs full or the server is away.
- **Model name + tok/s** — the live generation speed while generating; the
  average of the recent requests otherwise.
- **State line** — `idle`, or `generating · answering`,
  `reading · reading the prompt`, `writing a tool call: …` and the other
  phases Strata reports.
- **Detail row** (toggleable) — cache hit rate, draft acceptance and prefill
  speed, averaged over the recent requests.

When the server is unreachable the card explains itself instead of vanishing
(`Server unreachable`, `Server rejected the API key`, `No Strata server
found`), and you can turn that off with *Show while the server is
unreachable*.

Drag the card to move it — the position is remembered. Double-click it to put
it back in the default corner.

## Where the data comes from

Everything stays on your machine:

1. **Discovery** runs the bundled `discover.sh`, which looks at two Strata
   state folders and prints the newest run-config JSON:
   - `~/.strata/data/native-instances/` — the Strata desktop app
   - `~/.local/share/strata/install/` — `strata launch` from the terminal

   The run config carries the server's `host`, `port`, `api_key` and model
   name. The script reads those folders and nothing else, and writes nothing.
2. **Polling** is one `XMLHttpRequest` per tick to `<server>/metrics` with
   the server's own API key. No other host is ever contacted. The request is
   marked `// caelestia-audit: allow-network` for the store's safety scan;
   the endpoint is the local server's monitoring API, nothing leaves the PC.
3. If the server moves, restarts or changes its key, the widget re-runs
   discovery (at most every 15 s) and reconnects on its own.

## Settings

| Setting | Type | Default | What it does |
| --- | --- | --- | --- |
| Server URL | text | *(empty)* | Name a Strata server root (e.g. `http://127.0.0.1:8080`). Empty finds the running server automatically. |
| API key | text | *(empty)* | Override the key. Empty uses the key from the discovered run config. |
| Refresh interval (ms) | number | 2000 | How often the widget polls `/metrics`. |
| Show extra stats | toggle | on | The hit rate / drafts / prefill row. |
| Show while the server is unreachable | toggle | on | Keep the card visible with an explanation while Strata is down. |

The API key is stored the way the shell stores plugin settings (plain text in
the shell's settings file) — the same place Strata itself keeps it under
`~/.strata/`. If that bothers you, leave *Server URL* and *API key* empty and
let discovery read the key from Strata's own state files instead.

## Tweaking

The top of `DesktopWidget.qml` has a "Tweak these" block:

- `alignRight` / `alignBottom` / `edgeMargin` / `verticalMargin` — the default
  corner and its margins.
- `cardWidth`, `padding` — the card's shape.
- `ringSize`, `ringThickness`, `ringGap` — the context ring's shape.
- `onlyFirstScreen` — set `false` to show the card on every monitor.
- `fullBarAt`, `healthyColour`, `awayColour` — the ring's warning point and
  the idle / away colours.

Just above it, the `theme*` colour properties map the shell's Material palette
onto the names the widget uses; change them there to restyle the whole card.

`StrataSource.qml` is the data engine on its own (discovery, polling, the
derived readings), so the widget file stays about drawing. The `qmldir` lists
it as the plugin's one shared type; `DesktopWidget.qml` reaches the shell's
palette, font tokens and icon component the same way the other store widgets
do (`import qs.services`, `Caelestia.Config`, `qs.components`).

## Install / test

Copy (or symlink) this folder to `~/.config/caelestia/plugins/strata-monitor`,
then switch the plugin on in the shell's Plugins page. Turning it on and off
is live; after editing the files, use **Restart Shell** on the plugin's page
(or `caelestia shell restart`) so the shell recompiles them.

## Notes for reviewers

- `capabilities`: `background` (the desktop widget), `files:read` and
  `process` (discovery reads Strata's state folders through `discover.sh`),
  `network` (the single loopback `XMLHttpRequest`). Nothing else.
- `discover.sh` is the plugin's only shell-out: two `ls`/`cat` reads of known
  Strata folders. No downloads, no privilege escalation.
- No compiled artefacts; source only.
