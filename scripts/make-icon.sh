#!/bin/sh
# Builds Sources/Fourchette/Resources/AppIcon.icns from Assets/AppIcon.svg.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
swiftc -O -o "$tmp/render" "$here/scripts/render-svg.swift"
set="$tmp/AppIcon.iconset"; mkdir "$set"
for s in 16 32 128 256 512; do
  "$tmp/render" "$here/Assets/AppIcon.svg" "$set/icon_${s}x${s}.png" $s
  "$tmp/render" "$here/Assets/AppIcon.svg" "$set/icon_${s}x${s}@2x.png" $((s * 2))
done
iconutil -c icns -o "$here/Sources/Fourchette/Resources/AppIcon.icns" "$set"
rm -rf "$tmp"
echo "wrote Sources/Fourchette/Resources/AppIcon.icns"
