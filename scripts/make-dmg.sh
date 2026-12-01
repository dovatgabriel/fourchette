#!/bin/sh
# Packages build/Fourchette.app into build/Fourchette.dmg with an Applications shortcut.
# With a Developer ID identity and a notarytool keychain profile (NOTARY_PROFILE, default "fourchette"),
# the DMG is signed, notarized by Apple and stapled, so it opens on any Mac without warnings.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
version="${VERSION:-0.1.0}"
profile="${NOTARY_PROFILE:-fourchette}"
# CI keeps the notary profile in its own keychain; locally it's the login keychain.
keychain="${NOTARY_KEYCHAIN:+--keychain $NOTARY_KEYCHAIN}"
VERSION="$version" "$here/scripts/bundle.sh"

staging="$(mktemp -d)"
cp -R "$here/build/Fourchette.app" "$staging/"
ln -s /Applications "$staging/Applications"
# Stable name so the README can link to releases/latest/download/Fourchette.dmg.
dmg="$here/build/Fourchette.dmg"
rm -f "$dmg"
hdiutil create -quiet -volname "Fourchette $version" -srcfolder "$staging" -fs HFS+ -format UDZO "$dmg"
rm -rf "$staging"

identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
if [ -z "$identity" ]; then
  echo "built $dmg (not notarized: no Developer ID Application identity)"
  exit 0
fi
codesign --force --timestamp --sign "$identity" "$dmg"
if xcrun notarytool history --keychain-profile "$profile" $keychain >/dev/null 2>&1; then
  xcrun notarytool submit "$dmg" --keychain-profile "$profile" $keychain --wait
  xcrun stapler staple "$dmg"
  spctl --assess --type open --context context:primary-signature -v "$dmg"
  echo "built $dmg (signed, notarized, stapled)"
else
  echo "built $dmg (signed, NOT notarized: run 'xcrun notarytool store-credentials $profile' first)"
fi
