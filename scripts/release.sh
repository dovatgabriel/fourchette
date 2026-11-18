#!/bin/sh
# Publishes a GitHub release with a notarized DMG: scripts/release.sh 0.2.0
set -eu
version="${1:?usage: release.sh <version>}"
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
[ -z "$(git status --porcelain)" ] || { echo "working tree not clean"; exit 1; }
VERSION="$version" scripts/make-dmg.sh
# Refuse to ship a DMG that would trip Gatekeeper on other Macs.
xcrun stapler validate build/Fourchette.dmg
git tag -a "v$version" -m "Fourchette $version"
git push origin HEAD "v$version"
gh release create "v$version" build/Fourchette.dmg --title "Fourchette $version" --generate-notes
