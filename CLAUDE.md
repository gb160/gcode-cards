# gcode-cards: project rules

A custom UI module (Shortcuts, G-code and Live camera cards) for self-hosted Prusa Connect. Svelte 5 runes, built against Prusa Connect v0.1.0-beta.2.

## Layout
- `module.yaml`: manifest (cards, settings). `ui/src/cards/*.svelte`: the cards. `ui/src/locales/en.json`: texts.
- `scripts/build.sh`: full build (clones Prusa Connect into `.connect`, type-checks, builds, zips). Optional locally, GitHub Actions does it on every push.
- `scripts/install.sh`: waits for the Action of HEAD, downloads the zip, copies it in place into `~/docker/prusa-connect/modules/gcode-cards`.

## Making a change (the whole loop)
1. Edit the source.
2. Bump the version in BOTH `module.yaml` (`version:`) and `ui/package.json` (`"version"`), same number, patch bump for small changes.
3. Commit and `git push origin main`.
4. Run `bash scripts/install.sh` (waits for the green build, installs it).
5. Tell the user to press Settings > Extensions > Update and refresh the page. Do not recreate the container unless the version does not change.

## Rules
- The build must stay clean under `svelte-check --fail-on-warnings`: no unused variables, no state_referenced_locally warnings. A red Action means do not install.
- Never push to or modify prusa3d's repositories, and never commit `.connect/`, `node_modules/`, `dist/` or `out/`.
- Shortcut rows must not wrap text (rejected in 0.5.0); keep labels on one line and give the row the full width instead.
- No confirmation step on shortcuts (removed in 0.12.0). Enter in a number box runs the shortcut.
- Do not touch `config.yaml` or `compose.yaml` in the Pi's stack folder unless asked.
- Tile order is stored in each shortcut's summary as a `[#n]` tag (see `summary-tags.ts`). The editor must keep it when it saves a shortcut. Reorder writes `[#1]`, `[#2]`... to every shortcut of a section.
- Every tile is one small uniform size. A shortcut with a picker shows a down arrow after its name and opens its picker in a popover when pressed (0.13.1). No Run button (0.13.2). The picker is an open list of buttons, not a native select (0.13.3), so one press opens it and one more press on an entry runs it; Enter runs a typed number. Do not make tiles taller for pickers and do not go back to buttons of different widths.
- The Printer status card (0.14.0) must never show stale data as current: it reads the whole printer state every 2 s, overlays the live telemetry stream, and dims with a banner when nothing has arrived for 8 s. Keep that behaviour when changing it.
