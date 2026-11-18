#!/bin/sh
# Packages build/Fourchette.app into build/Fourchette-<version>.dmg with an Applications shortcut.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
version="${VERSION:-0.1.0}"
VERSION="$version" "$here/scripts/bundle.sh"
staging="$(mktemp -d)"
cp -R "$here/build/Fourchette.app" "$staging/"
ln -s /Applications "$staging/Applications"
dmg="$here/build/Fourchette-$version.dmg"
rm -f "$dmg"
hdiutil create -quiet -volname "Fourchette" -srcfolder "$staging" -fs HFS+ -format UDZO "$dmg"
rm -rf "$staging"
echo "built $dmg"
