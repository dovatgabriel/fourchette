# Decisions

Short log of choices that are not obvious from the code.

## Build & structure
- **Swift Package, no Xcode project.** `swift build` / `swift test` work from the CLI. The app is an executable target run as a regular SwiftUI app; an `.app` bundle (Info.plist, icon) gets added by a small script when needed.
- **Three modules.** `GitKit` (process, parsing, models, graph layout: no UI, fully tested), `TerminalKit` (terminal drawing and keys, no git, tested) and `Fourchette` (the SwiftUI app and the terminal app). Views never import `Foundation.Process`.
- **Swift Testing** (`import Testing`) over XCTest: ships with the toolchain, nicer expectations.
- **No external dependency** so far.

## Git access
- `GitClient` is an actor and the only place that spawns `git` (`/usr/bin/git`).
- Every call sets `LC_ALL=C`, `GIT_TERMINAL_PROMPT=0` (never hang on a password prompt), `GIT_OPTIONAL_LOCKS=0` (read commands don't take `index.lock` away from the user's own git), `core.quotepath=off`, `color.ui=never`.
- Log records use `%x1f` / `%x1e` separators (subjects can't contain them). The body is fetched separately on selection, so the list stays light.
- History is loaded in pages with `--topo-order --skip --max-count`. Same args mean the same order, so pages line up and the graph layout continues across pages.
- Commit diffs use `--diff-merges=first-parent`: a merge shows what it brought into the branch, as Fork does.
- Diff text is split on raw LF bytes, so CRLF lines keep their `\r` (Swift treats `\r\n` as one Character).
- Cancelling the Swift task terminates the git process.
- `GIT_EDITOR=true` on every call: `merge --continue`, `rebase --continue`… keep git's prepared message instead of waiting on an editor that can't open.
- `pull` runs bare, so the user's `pull.rebase` / `pull.ff` config decides; git's own message explains divergent branches.
- A write that leaves a merge, rebase, cherry-pick or revert half done isn't shown as an error: the Local Changes banner takes over (conflict list, continue, abort). In-progress state comes from marker files in the git dir (`MERGE_HEAD`, `rebase-merge`…).
- Hunk and line staging builds a patch from the parsed hunk and feeds it to `git apply --cached` on stdin. Unselected lines of the side the patch applies to stay as context; the others are dropped. Selected lines move next to their partners so "a → A" picked out of "a b → A B" gives "A b". Only plain modifications get it: new, deleted and renamed files need headers a hunk patch lacks.
- `branch -d` first; an unmerged branch asks a second time before `-D`.

## CI
- Off by default, enabled in Settings: it spawns `gh` / `glab` in the background and spends the user's API quota. Toggling applies to every open tab.
- Pipelines go through the `gh` / `glab` CLIs (`gh api …/check-runs`, `gh pr list`, `glab api projects/:id/pipelines…`): their login is reused. GitHub vs GitLab is decided by "github" / "gitlab" in the `origin` host. An SSH remote's host goes through `ssh -G` first, so an alias from `~/.ssh/config` (`git@gitlab-work:…`, often used for a second account's key) resolves to the real host.
- The CLIs are looked up in `PATH` plus `/opt/homebrew/bin` and `/usr/local/bin`, since an app launched from Finder gets a minimal `PATH`.
- GitHub status rolls up check runs and workflow runs: a job that `needs` another only becomes a check run once queued, while its workflow run stays in progress in between.
- Badges cost one call: the 100 latest workflow runs (GitHub) or pipelines (GitLab), plus the check rollup that `gh pr list` returns per PR. Jobs are loaded only for the commit open in the detail pane, which shows a Checks section only when that commit had CI.
- Polling: every 10 s while a pipeline is pending/running or for 2 min after refs move (the provider needs a few seconds to register a pushed pipeline), every 60 s otherwise, never while the app is in the background.
- Job logs show the last 400 lines; on GitHub only failed steps when the job failed.

## Code review
- Ported from Nitpick's review: the branch is diffed from its merge-base with the base to the working tree (untracked files left out), lockfiles / secrets / generated / vendored files are filtered out, and the prompt numbers every line with its new-file number.
- Runs `claude -p` so the user's Claude login is used and no key is stored. Isolated from the user's own Claude setup: `--setting-sources ""` (no hooks, plugins or CLAUDE.md), `--strict-mcp-config`, `--system-prompt` replaced, tools limited to Read/Grep/Glob with Read deny rules on secret files, no saved session. `--bare` is not an option: it never reads the claude.ai login.
- The answer comes back as `structured_output` validated against a JSON schema (`--json-schema`), so there is no lenient JSON scraping.
- Each comment carries a verbatim copy of its lines; it is re-anchored on that copy, falls back to a whole-file comment when it can't be found, and Apply refuses rather than guess. After an apply, the file's other comments are re-anchored on the new content.
- Symlinked files are never read for a review: the target may be a secret outside the repository, and applying a suggestion would replace the link with a plain file.
- Reviews live in memory only; a new review replaces the previous one.
- Each file shows only its diff lines within 3 lines of a comment, regrouped into hunks: a new or rewritten file would otherwise show whole.
- A comment copies as a prompt (place, severity, message, suggestion) to paste into a coding agent that already has the repository open; nothing can push text into a running CLI session.
- The review opens in the detail pane from the Review button at the top right of the history, as one column (summary, then each file with comments, its diff carrying them). Picking a commit brings its detail back.
- Providers are grouped by vendor, login before key: Anthropic (Claude Code CLI or API key), OpenAI (Codex CLI or API key), Google (API key only: Google moved personal-account logins from Gemini CLI to another tool, and Gemini CLI has neither a schema nor a read-only mode), Local (any OpenAI-compatible server: LM Studio, Ollama's `/v1`).
- Login providers drive the vendor's CLI with its saved login, so no key is stored. Codex runs `codex exec --sandbox read-only --ignore-user-config --ephemeral --output-schema … --output-last-message …` with the prompt on stdin. Unlike Claude Code it has no per-file deny rules: the prompt asks it to stay away from secrets.
- A missing CLI is installed from Settings with `brew install --cask claude-code|codex` (plain binaries, no password); sign-in opens Terminal through a throwaway `.command` file, so no Automation permission is needed. The status is checked again whenever the app becomes active.
- HTTP providers get one request in their structured-output mode (`output_config.format`, `response_format: json_schema`, `responseJsonSchema`) with the same schema, and no file tools.
- Anthropic API requests set `effort: high` and opt into `fallbacks: "default"` (beta `server-side-fallback-2026-07-01`) except on Haiku, which has no server-side fallback.
- API keys live in the login Keychain (generic password per provider, accessible when unlocked), never in UserDefaults. Checks that run on their own (which providers are ready, the Settings field) only look for the key's presence, which never asks for the Keychain password; the key itself is read when a review runs. A local model's context length is set in the server (LM Studio when loading, Ollama's model settings); 32k or more fits a typical branch.
- Vendor marks are Simple Icons SVGs (CC0) rendered by `NSImage` as template images; Local uses a system symbol.

## Pull requests & issues
- Two sidebar entries under Local Changes and All Commits, shown whenever the remote is on GitHub / GitLab and its CLI is installed, CI on or off: they reuse the CLI login and spawn nothing until opened.
- Lists and details: `gh pr|issue list/view --json` on GitHub, the REST API through `glab api` on GitLab (system notes dropped). Actions go through the CLI subcommands (`comment`/`note`, `close`, `reopen`, `merge`, `ready`/`update --draft`, `review`/`approve`, `checkout`, `issue create`).
- Loaded on demand and after each action, never polled. 100 most recently updated items per list. The open requests' check badges come from the same listing when CI is on; the sidebar lists them only in the tab.
- A request's diff comes from `gh pr diff` / `glab mr diff --raw` and goes through the same parser and `DiffView` as commits.
- Merge and close ask first; GitLab merges with `--auto-merge=false` so it merges now instead of waiting on the pipeline. GitLab has no "request changes": only approve/revoke.
- Comment bodies render inline markdown only. Inline review threads, label/assignee editing and creating requests are left to the browser.
- Laid out like GitHub: list rows with state icon, title, colored labels, checks, review decision and author, plus hover actions and a context menu with every action; the detail has a solid state pill, a timeline of comment cards, a merge box (draft, conflicts, reviews, checks, then a merge button remembering its method) and a composer that can close or reopen with the comment.
- Approve and request changes are hidden on the viewer's own requests: both forges refuse them. The viewer comes from `gh api user` / `glab api user`.
- A request's files sit beside the diff when the pane is at least 640 pt wide, stacked otherwise.
- Merge is a green split button in the header and the merge box: a click merges with the last method used (asking first), the arrow picks another. It stays locked while the draft flag is on; while checks run the button waits, and only the arrow merges, after a warning (a check can stay pending for good).
- Each action button shows a spinner in place of its title while it runs; the other actions wait meanwhile.
- Descriptions and comments render headings, list items, quotes and fenced code as blocks, the rest as inline markdown; HTML comments are hidden like on the forges.

## CI/CD tab
- A sidebar entry beside Pull Requests and Issues, CI setting on or off, through the same CLI login. Laid out like GitLab's pipeline table: status with duration and age, pipeline number, commit title, ref and sha, who ran it, a stage graph, and actions.
- The 50 latest pipelines (GitHub: workflow runs). Jobs load per row as it comes on screen, for its stage graph, then stay cached; only running ones are read again. The list refreshes every 10 s while the tab is open and something runs.
- The detail has GitLab's tabs: the pipeline graph (one column per stage), all jobs, failed jobs. Without stages (GitHub) there is no graph tab: the jobs table opens directly. A click on a finished job opens its log; retry and cancel act on the pipeline (GitHub: `gh run rerun --failed`, `gh run cancel`).

## Releases
- The Release button (CI/CD tab; `N` in the terminal) starts the repository's own release workflow when it has one: an active GitHub Actions workflow named or filed as release (preferred) or deploy, whose `on:` includes `workflow_dispatch`. It runs with `gh workflow run <file> --ref <branch> -f …`, like Run workflow on GitHub; the version goes into an input called version or tag, the other inputs are asked with their defaults and choices.
- Without such a workflow (and always on GitLab), the release and its tag are created directly: `gh release create --generate-notes` on GitHub, `glab release create --ref` with the commit subjects since the last version on GitLab. Whatever the repository runs on new tags starts from there.
- The workflow's `on:` is read with a small indentation reader, not a YAML parser: it covers the usual forms (`on: workflow_dispatch`, a list, a map with inputs). The file is read from the branch being released.
- The version is suggested as the next patch after the highest MAJOR.MINOR.PATCH tag, with Patch / Minor / Major buttons; the tag keeps the latest one's `v` (or not). It refuses anything that isn't MAJOR.MINOR.PATCH and a tag that already exists on the forge. The branch is origin's default branch unless changed.

## Accounts
- Settings shows the default `gh` / `glab` logins (`auth status`) and signs them in through Terminal, with the same `.command` file as the review CLIs.
- Any number of extra accounts, on any host. `gh` and `glab` keep one login per host, so each extra account gets its own CLI configuration directory (`GH_CONFIG_DIR` / `GLAB_CONFIG_DIR` under Application Support), signed in with the CLI's browser flow in Terminal. The token is stored in plaintext in that directory (mode 700): the macOS keyring entry is per host and would overwrite the default login. SSH is chosen as git protocol so the login doesn't install itself as git's credential helper.
- glab reads the keyring's token for a host even from an empty directory, so a login only counts as finished once its directory holds a token.
- Hosts without a browser login can take a pasted token, kept in the login Keychain and passed as `GITLAB_TOKEN` (with `GITLAB_HOST`, since glab sends an environment token only to known hosts) or `GH_TOKEN` / `GH_ENTERPRISE_TOKEN`.
- Each repository uses the account picked above its request list. With none picked, the default login if it can see the project, else the first account that can, remembered for next time: one extra request at most, only when other accounts exist for that host.

## Terminal
- The terminal version is the same executable: run as `fourchette` (a symlink) or with `--tui`, it draws in the terminal instead of starting the Mac app, on the very same models (`Repository`, `ForgeModel`, `PipelinesModel`, `ReviewModel`). No second copy of any git or forge logic.
- Through a symlink macOS doesn't see the app bundle, so settings would land in another defaults domain: the command restarts itself (`execv`) from its real path inside the app. The Install button in Settings → About links `fourchette` from the first writable folder of `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, and never replaces a `fourchette` that isn't Fourchette.
- Started inside a repository it shows that repository; elsewhere it lists the repositories one or two levels below (plus the Mac app's recent ones) and opens each in a tab.
- `TerminalKit` has no dependency: raw mode through termios, alternate screen, a cell canvas diffed row by row into escape sequences, a key decoder for UTF-8 and escape sequences, display width with wide characters counted twice. The terminal is restored on exit, Ctrl-C, kill and crash signals.
- Keys are read on their own thread with `poll`, so it can pause while an editor or a login owns the terminal. The main actor runs on the main run loop (`dispatchMain` would run it from a worker thread), and the screen is redrawn every 100 ms from model state: only changed rows are sent.
- Long text (commit message, comment, request for changes, new issue) goes through `$VISUAL` / `$EDITOR`, like `git commit`; everything below a scissors line is dropped, an empty text cancels. Logins (`gh` / `glab auth login`) run right in the terminal.
- Same palette as the dark theme in 24-bit color, on the terminal's own background. Below 110 columns the list and the detail take turns instead of sharing the screen; below 80 the sidebar hides.

## Updates
- At launch the app asks GitHub's public API for the latest release and shows **Update x.y.z** in the top bar when it's newer; a click opens the DMG in the browser. Nothing installs itself: no updater framework, no background download. Development builds (no version in Info.plist) skip the check.
- Releases are built by the Release workflow on a `v*` tag or a manual run: tests, universal build, Developer ID signature from the `release` environment's secrets (owner approval per run) in a throwaway keychain, notarization with an App Store Connect API key, staple, GitHub release. It refuses to publish without the signing secrets, since an unsigned DMG is blocked by Gatekeeper.
- Homebrew: this repository is its own tap (`Casks/fourchette.rb`), so no second repository to own. The cask is bumped by `scripts/bump-cask.sh` through a pull request after each release, not by the workflow, which would need write access to `main` past its review rule.
- A copy installed by Homebrew (a `Caskroom/fourchette` entry) updates through it: the **Update** button runs `brew update && brew upgrade --cask fourchette` in Terminal, and only shows once the cask on `main` names the new release, since `brew upgrade` can't install anything newer. The DMG would leave Homebrew believing the old version is installed.

## Graph
- Lanes never move sideways. A freed lane leaves a hole that the next branch reuses. Only edges touching a node are diagonal, so there are no confusing crossings.
- The first parent always stays in the node's lane, so mainline history stays leftmost. Duplicate lanes converge when they reach the shared parent.
- Lane colors cycle through a fixed palette of 8 (desaturated tints, defined in `Theme`).
- Layout of 50k commits takes ~0.2 s (tested), so it runs on each page without caching.

## Testing
- `scripts/make-test-repo.sh` builds a deterministic repo (fixed dates, so fixed SHAs): 2 merges, tag, stash, rename, binary, CRLF, staged/unstaged/untracked files.
- `scripts/update-fixtures.sh` regenerates the parser fixtures from that repo with the exact invocations `GitClient` uses.

## UI
- App text is in English.
- Dark mockup validated on 2026-11-18 (https://claude.ai/artifact/CSqrnD7Cg4VKgMy42vGE3n), with a compact file tree in commit detail (20 pt folder rows, 22 pt file rows, no gaps).
- Default font for the **whole UI and code**: **Cascadia Code** (SIL OFL), with SF Mono as the fallback, base UI size 12 pt. macOS doesn't ship it, so the TTF gets bundled as a package resource and registered at launch with `CTFontManagerRegisterFontsForURL`. Both fonts can be changed in Settings.
- Accent `#7AA2F7`. Lane palette: slate `#8AA4C8`, sage `#93B48A`, ochre `#C9A66B`, rose `#C48DA2` (+4 to define). Merge commits get a hollow node.
- Graph density follows Fork: 22 pt rows (18 compact), 10 pt between lanes, 2.5 pt node radius (2 compact), 1.25 pt lines, 16 pt badges.

## App shell
- Custom tab bar in a hidden title bar (one tab per repo, like Fork). Only the top bar drags the window: a draggable background turns every drag over text into a window move, so nothing could be selected. Open tabs are restored at launch; up to 12 recents.
- History list is an `NSTableView` (virtualized, fixed row height) whose cells host a reused SwiftUI row; the graph is drawn per row in a `Canvas`. 50k commits: first page on screen in ~0.12 s, full history in ~1.6 s (release build).
- Avatars are local initials on a muted color derived from the email. No Gravatar: it would send every author's email hash to a third party.
- Layout under pressure: the detail pane takes at most 55% of the space; secondary columns step aside (author name < 720 pt, avatar < 560 pt, date < 440 pt); the sidebar auto-hides below 900 pt.
- Diffs: one file at a time (the selected one), files over 400 lines start folded. Syntax tinting covers keywords, strings and comments only. Split view gives each side exactly half the pane (long lines clip within their side), and row ids carry their hunk: offsets alone repeat across hunks and the lazy stack then drops a row.
- App icon: `Assets/AppIcon.svg` → `scripts/make-icon.sh` → `AppIcon.icns`, set at runtime too so `swift run` shows it in the Dock.
- `scripts/bundle.sh` builds `build/Fourchette.app`, signed with a Developer ID, else an Apple Development identity (one signature from build to build, so the Keychain's Always Allow sticks), else ad hoc. The SwiftPM resource bundle lives in `Contents/Resources` (`AppResources.bundle` looks there first) because codesign rejects extra files at the .app root.
- Bundle id `ch.gabrieldovat.fourchette` (personal project).
- `scripts/make-dmg.sh` wraps the app in `build/Fourchette.dmg` with an Applications shortcut (`hdiutil`, no third-party tool). With a Developer ID Application certificate it signs with hardened runtime, then notarizes (`notarytool`, keychain profile `fourchette`) and staples, so the DMG opens on any Mac without warnings.
- `scripts/release.sh <version>` tags, pushes and creates a GitHub release with that DMG. The asset keeps a stable name so the README links to `releases/latest/download/Fourchette.dmg`.
- Debug aids: `FOURCHETTE_SNAPSHOT=<png>` (+ `FOURCHETTE_SNAPSHOT_SIZE=WxH`) renders the window to a PNG; `FOURCHETTE_SIDEBAR=pullRequests|issues|pipelines` opens that entry at launch; `FOURCHETTE_TUI_FRAME=WxH:keys:path` makes the terminal version type the keys and write one frame's text to path; `FOURCHETTE_TIMING=1` logs history load times. `scripts/make-big-repo.py` builds a 50k-commit repo.
- Selected commit row: neutral white/black lift (8% / 7%) instead of an accent tint, so lane colors stay readable; the accent tint is kept for the HEAD badge. Dark tertiary text raised to `#8F8F98` to stay AA on the selected row.
- Detail pane: cross-fades (200 ms, ease-out, 4 pt rise) and keeps the previous commit on screen until the next one has loaded, so there is no blank flash. Toggle with ⌘B, the top-bar icon or its own ×.
- Open the current commit in its own window with **⇧⌘M** (not ⌘M, which is the system-wide Minimize). The window loads independently and can walk parents.
- ↑/↓ move the commit selection from anywhere in the window except text fields (local key monitor), not only when the table has focus.
