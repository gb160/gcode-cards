#!/usr/bin/env bash
# Run on the Pi: installs the latest gcode-cards release and restarts Connect.
#   bash update-on-pi.sh YOURUSER/gcode-cards        (public repo, only needs curl)
set -euo pipefail
REPO=${1:?usage: update-on-pi.sh OWNER/REPO}
STACK=${STACK:-$HOME/docker/prusa-connect}
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

curl -fsSL -o "$TMP/gcode-cards-release.zip" "https://github.com/$REPO/releases/latest/download/gcode-cards-release.zip"
unzip -q "$TMP"/*-release.zip -d "$TMP/x"
[ -f "$TMP/x/gcode-cards/module.yaml" ] || { echo "zip looks wrong" >&2; exit 1; }

DEST=$STACK/modules/gcode-cards
[ -d "$DEST" ] && mv "$DEST" "$DEST.old-$(date +%Y%m%d-%H%M%S)"
mv "$TMP/x/gcode-cards" "$DEST"
chmod -R a+rX "$DEST"; chmod 755 "$DEST"

cd "$STACK" && docker compose up -d --force-recreate
echo "Now: Settings > Extensions > Update, then refresh."
