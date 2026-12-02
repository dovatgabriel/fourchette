#!/bin/sh
# Points the Homebrew cask at a published release and opens the pull request. Run it once the Release workflow
# has published the DMG. Usage: scripts/bump-cask.sh 0.3.0
set -eu
version="${1:?usage: bump-cask.sh <version>}"
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
echo "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "version must be MAJOR.MINOR.PATCH"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "working tree not clean"; exit 1; }
dmg="$(mktemp -d)/Fourchette.dmg"
curl -fsSL -o "$dmg" "https://github.com/dovatgabriel/fourchette/releases/download/v$version/Fourchette.dmg" \
  || { echo "no Fourchette.dmg in release v$version yet"; exit 1; }
sha="$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
git fetch -q origin main
git switch -c "chore/cask-$version" origin/main
sed -i '' -e "s/^  version \".*\"/  version \"$version\"/" -e "s/^  sha256 \".*\"/  sha256 \"$sha\"/" Casks/fourchette.rb
git commit -m "chore(cask): fourchette $version" Casks/fourchette.rb
git push -u origin "chore/cask-$version"
gh pr create --fill --body "Points the Homebrew cask at Fourchette $version (sha256 $sha)."
