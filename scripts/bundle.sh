#!/bin/sh
# Builds a release Fourchette.app in ./build.
# Signs with the first "Developer ID Application" identity in the keychain (hardened runtime, ready for
# notarization), or SIGN_IDENTITY if set; else an "Apple Development" one; ad-hoc as a last resort.
set -eu
version="${VERSION:-0.1.0}"
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
# Universal binary: Apple silicon and Intel.
swift build -c release --arch arm64 --arch x86_64
bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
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
  <key>CFBundleIdentifier</key><string>ch.gabrieldovat.fourchette</string>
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
identities="$(security find-identity -v -p codesigning)"
# Developer ID to ship; otherwise an Apple Development identity, so local builds keep one signature from build to
# build and the Keychain's "Always Allow" sticks (an ad-hoc signature changes every build and asks again).
identity="${SIGN_IDENTITY:-$(printf '%s\n' "$identities" | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
identity="${identity:-$(printf '%s\n' "$identities" | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)}"
if [ -n "$identity" ]; then
  codesign --force --deep --options runtime --timestamp --sign "$identity" "$app"
  echo "signed with $identity"
else
  codesign --force --deep --sign - "$app"
  echo "no Developer ID Application identity: ad-hoc signed (fine locally, blocked by Gatekeeper elsewhere)"
fi
echo "built $app"
