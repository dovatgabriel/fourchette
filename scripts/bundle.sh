#!/bin/sh
# Builds a release Fourchette.app in ./build, ad-hoc signed (no Apple Developer ID).
set -eu
version="${VERSION:-0.1.0}"
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="$here/build/Fourchette.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Fourchette" "$app/Contents/MacOS/"
cp -R "$bin/Fourchette_Fourchette.bundle" "$app/Contents/Resources/"
cp Sources/Fourchette/Resources/AppIcon.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Fourchette</string>
  <key>CFBundleIdentifier</key><string>ch.socraft.fourchette</string>
  <key>CFBundleExecutable</key><string>Fourchette</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --deep --sign - "$app"
echo "built $app"
