#!/bin/sh
# Regenerates Tests/GitKitTests/Fixtures from make-test-repo.sh, using the same git invocations as GitClient.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
out="$here/Tests/GitKitTests/Fixtures"
repo="$(mktemp -d)/repo"
"$here/scripts/make-test-repo.sh" "$repo" >/dev/null
cd "$repo"
g() { LC_ALL=C git -c core.quotepath=off -c color.ui=never "$@"; }
mkdir -p "$out"
g log --topo-order --format='%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1e' --branches --remotes --tags HEAD -- > "$out/log.txt"
g status --porcelain=v2 -z --branch --untracked-files=all > "$out/status.bin"
g for-each-ref --format='%(refname)%00%(objectname)%00%(*objectname)%00%(HEAD)%00%(upstream:short)%00%(upstream:track,nobracket)' refs/heads refs/remotes refs/tags > "$out/refs.bin"
g stash list --format='%H%x1f%gd%x1f%ct%x1f%s' > "$out/stash.txt"
# Commit with a rename + binary file, and one with a CRLF file.
g show --format= -M --diff-merges=first-parent --patch --no-ext-diff "feat/ui~1" -- > "$out/diff-rename.patch"
g show --format= -M --diff-merges=first-parent --patch --no-ext-diff "feat/ui" -- > "$out/diff-binary.patch"
g show --format= -M --diff-merges=first-parent --patch --no-ext-diff "main^{/add crlf}" -- > "$out/diff-crlf.patch"
g diff -M --no-ext-diff -- > "$out/diff-worktree.patch"
rm -rf "$(dirname "$repo")"
echo "fixtures written to $out"
