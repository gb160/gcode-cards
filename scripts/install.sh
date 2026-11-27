#!/usr/bin/env bash
# Run on the Pi from the repo clone, after pushing to main.
# Waits for the GitHub Action of the current commit, downloads its zip and
# copies it into the live module folder. Then press Update in Settings > Extensions.
#   bash scripts/install.sh
set -euo pipefail

REPO=${REPO:-gb160/gcode-cards}
STACK=${STACK:-$HOME/docker/prusa-connect}
DEST=$STACK/modules/gcode-cards
cd "$(dirname "$0")/.."

SHA=$(git rev-parse HEAD)
git fetch -q origin main
git merge-base --is-ancestor "$SHA" origin/main || { echo "HEAD is not pushed to main yet. Push first." >&2; exit 1; }

echo "== waiting for the build of ${SHA:0:7}"
RUN=""
for _ in $(seq 1 30); do
  RUN=$(gh run list --repo "$REPO" --workflow build.yml --branch main --limit 20 --json databaseId,headSha \
    --jq "map(select(.headSha == \"$SHA\")) | .[0].databaseId // empty" 2>/dev/null || true)
  [ -n "$RUN" ] && break
  sleep 5
done
[ -n "$RUN" ] || { echo "no build found for this commit" >&2; exit 1; }
gh run watch "$RUN" --repo "$REPO" --exit-status

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
gh run download "$RUN" --repo "$REPO" -n gcode-cards-release --dir "$TMP"
unzip -q "$TMP"/*-release.zip -d "$TMP/x"
[ -f "$TMP/x/gcode-cards/module.yaml" ] || { echo "zip looks wrong" >&2; exit 1; }

echo "== installing into $DEST"
rm -rf "$HOME/gcode-cards.backup"
cp -a "$DEST" "$HOME/gcode-cards.backup"
cp -r "$TMP/x/gcode-cards/." "$DEST/"
chmod -R a+rX "$DEST"
grep -m1 '^version:' "$DEST/module.yaml"
echo "Installed. Now: Settings > Extensions > Update, then refresh. Backup of the old version: ~/gcode-cards.backup"
