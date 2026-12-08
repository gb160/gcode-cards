#!/usr/bin/env bash
# Builds gcode-cards against a Prusa Connect checkout and writes the release zip.
#   scripts/build.sh [connect-dir]     (default: ./.connect, cloned at $CONNECT_TAG)
# CI runs exactly this; it also works on any machine with node 24, corepack and git.
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
CONNECT_TAG=${CONNECT_TAG:-v0.1.0-beta.2}
CONNECT=${1:-$HERE/.connect}

if [ ! -d "$CONNECT/.git" ]; then
  git clone --depth 1 --branch "$CONNECT_TAG" https://github.com/prusa3d/prusa-connect.git "$CONNECT"
fi

export CI=true HUSKY=0
corepack enable

# The shared packages the module's UI imports, built the way Prusa's Dockerfile does.
if [ ! -d "$CONNECT/packages/svelte/dist" ]; then
  (cd "$CONNECT/packages/typescript" && pnpm install --frozen-lockfile && pnpm run build)
  (cd "$CONNECT/packages/svelte" && pnpm install --frozen-lockfile --ignore-scripts && pnpm run build)
fi

# The module is built in place inside the checkout, then removed again.
DEST="$CONNECT/extensions/gcode-cards"
rm -rf "$DEST"
mkdir -p "$DEST"
tar --exclude=.git --exclude=.connect --exclude=node_modules --exclude=dist --exclude=out -C "$HERE" -cf - . | tar -C "$DEST" -xf -
CHECK="$CONNECT/cmd/check-gcode-manifest"
trap 'rm -rf "$DEST" "$CHECK"' EXIT

# Would Prusa Connect accept the manifest? (A bad setting key once hid an update.)
mkdir -p "$CHECK"
cp "$HERE/scripts/check-manifest/main.go" "$CHECK/main.go"
(cd "$CONNECT" && go run ./cmd/check-gcode-manifest "$DEST/module.yaml")

(cd "$DEST/ui" && pnpm install --frozen-lockfile && pnpm run check:svelte && pnpm run build)

VERSION=$(sed -n 's/^version: *//p' "$DEST/module.yaml" | head -n1)
STAGE=$(mktemp -d)
mkdir -p "$STAGE/gcode-cards/ui/locales"
cp "$DEST/module.yaml" "$STAGE/gcode-cards/"
cp "$DEST/ui/dist/ui/index.js" "$STAGE/gcode-cards/ui/"
cp "$DEST/ui/dist/ui/locales/en.json" "$STAGE/gcode-cards/ui/locales/"
mkdir -p "$HERE/out"
OUT="$HERE/out/gcode-cards-$VERSION-release.zip"
rm -f "$OUT"
(cd "$STAGE" && zip -qr "$OUT" gcode-cards)
rm -rf "$STAGE"
echo "built $OUT"
