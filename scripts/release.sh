#!/bin/sh
# Starts a release: tags HEAD as v<version> and pushes it. The Release workflow on GitHub then tests, builds,
# signs, notarizes and publishes Fourchette.dmg. Usage: scripts/release.sh 0.2.0
set -eu
version="${1:?usage: release.sh <version>}"
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "version must be MAJOR.MINOR.PATCH"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "working tree not clean"; exit 1; }
git tag -a "v$version" -m "Fourchette $version"
git push origin HEAD "v$version"
echo "pushed v$version: follow the build with 'gh run watch' or in the Actions tab"
