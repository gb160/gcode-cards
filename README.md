# gcode-cards

Shortcuts, G-code and Live camera cards for Prusa Connect local.

## Releasing
1. Edit, bump `version:` in `module.yaml` and `ui/package.json`.
2. `git tag v0.12.1 && git push --tags`. GitHub Actions builds it and attaches `gcode-cards-release.zip` to a release.
3. On the Pi: `bash scripts/update-on-pi.sh OWNER/gcode-cards`, then Settings > Extensions > Update.

Every push also builds the module and keeps the zip as a run artifact, so a broken type-check shows up as a red cross.

## Pinned to
Prusa Connect `v0.1.0-beta.2` (`CONNECT_TAG` in `scripts/build.sh`). When you upgrade Connect, change that tag.
