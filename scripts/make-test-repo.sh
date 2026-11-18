#!/bin/sh
# Builds a small repo with branches, merges, a tag, a stash, a rename, a CRLF file and a binary file.
# Dates are fixed so the output is deterministic (used to regenerate test fixtures).
set -eu
dir="${1:?usage: make-test-repo.sh <dir>}"
rm -rf "$dir"; mkdir -p "$dir"; cd "$dir"
git init -q -b main
git config user.name "Ada Lovelace"; git config user.email ada@example.com
git config commit.gpgsign false; git config core.autocrlf false
t=1700000000
at() { t=$((t + 3600)); export GIT_AUTHOR_DATE="@$t +0000" GIT_COMMITTER_DATE="@$t +0000"; }
c() { at; git commit -q "$@"; }

printf 'hello\nworld\n' > README.md; git add .; c -m "chore: initial commit"
printf 'line1\r\nline2\r\n' > crlf.txt; git add .; c -m "feat: add crlf file"
git checkout -q -b feat/login
printf 'login\n' > login.txt; git add .; c -m "feat(auth): add login"
printf 'login\nlogout\n' > login.txt; git add .; c -m "feat(auth): add logout"
git checkout -q main
printf 'hello\nthere\nworld\n' > README.md; git add .; c -m "docs: expand readme"
at; git merge -q --no-ff feat/login -m "Merge branch 'feat/login'"
git checkout -q -b feat/ui
git mv README.md docs.md; c -m "refactor: rename readme"
printf '\000\001\002' > logo.bin; git add .; c -m "feat(ui): add logo"
git checkout -q main
printf 'fix\n' > fix.txt; git add .; c -m "fix: hotfix"
at; git tag -a v1.0 -m "v1.0"
git checkout -q -b fix/typo
printf 'fix!\n' > fix.txt; git add .; c -m "fix: typo"
git checkout -q main
at; git merge -q --no-ff feat/ui -m "Merge branch 'feat/ui'"
printf 'wip\n' >> fix.txt; at; git stash -q -m "wip on fix"
# Leave some working-tree state for status: staged, unstaged, untracked.
printf 'staged\n' > staged.txt; git add staged.txt
printf 'hello?\n' >> docs.md
printf 'new\n' > untracked.txt
