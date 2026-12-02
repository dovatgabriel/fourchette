<p align="center">
  <img src="Assets/AppIcon.svg" width="128" height="128" alt="Fourchette app icon">
</p>

<h1 align="center">Fourchette</h1>

<p align="center">
  A quiet, native Git client for macOS.<br>
  The content is the star: commits and diffs up front, the interface out of the way.
</p>

<p align="center">
  <a href="https://github.com/dovatgabriel/fourchette/releases/latest/download/Fourchette.dmg"><b>Download for macOS</b></a>
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?style=flat-square">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-111?style=flat-square">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-111?style=flat-square">
</p>

<p align="center">
  <img src="Assets/screenshot.png" alt="Fourchette showing a repository: commit graph with branch badges, sidebar with grouped branches, and commit detail" width="100%">
</p>

---

## Features

- **Commit graph** with calm, desaturated lanes, hollow merge nodes and branch/tag badges. Stays fluid on 50,000+ commits (paged loading, virtualized rows).
- **Commit detail**: message, metadata, compact file tree, unified or side-by-side diff with light syntax tinting. Opens in its own window with <kbd>⇧</kbd><kbd>⌘</kbd><kbd>M</kbd>.
- **Local changes**: stage, unstage and discard files (discard always asks first), or stage single hunks and lines straight from the diff. Commit and amend from the same view.
- **Sync**: fetch, pull and push from the toolbar; a branch without upstream gets published and tracked. Ahead/behind counts on every branch.
- **Branches, tags and stashes** from their context menus: check out, create, rename, delete, push tags, apply, pop and drop stashes.
- **Merge, rebase, cherry-pick and revert** from a commit or branch context menu. Conflicts get their own list, with mark resolved, continue and abort.
- **CI, live**: pipeline status on branches, commits and open pull/merge requests, jobs with durations, logs and retry in the commit detail. Turn it on in Settings (<kbd>⌘</kbd><kbd>,</kbd>); it uses the `gh` or `glab` CLI you're already logged into.
- **Pull/merge requests and issues**, laid out like GitHub: filter, search, read the conversation with its reviews and checks, comment, approve or request changes, merge (locked while checks run), close, reopen, mark as draft and check out. Changed files sit beside their diff.
- **CI/CD tab**, laid out like GitLab: the latest pipelines or workflow runs with their stage graph, jobs by stage, logs, retry and cancel.
- **Releases**: one button publishes a new version. It runs the repository's release workflow when it has one, or creates the release and its tag directly.
- **Several accounts**: connect any number of GitHub or GitLab accounts, even on the same host, through the browser login. Each repository uses the first account that can see it, or the one you pick.
- **AI code review**: reviews the current branch against a base (committed and uncommitted changes), shows each comment under its line in the diff, and applies suggested fixes in one click before committing them. Pick the provider in Settings: Anthropic or OpenAI with your account login (through the `claude` or `codex` CLI, which Fourchette offers to install) or an API key, Google with an API key, or a local model (LM Studio, Ollama or any OpenAI-compatible server). Keys stay in the Keychain.
- **Update notice**: when a newer release is out, the top bar offers it; a click downloads the DMG.
- **File history and blame**, following renames, from any file's context menu.
- **Search** commits by message, author or hash.
- **Tabs** for several repositories, recent repositories, drag a folder onto the window to open it.
- **Live refresh**: the app follows changes on disk through FSEvents.
- **Typography you choose**: [Cascadia Code](https://github.com/microsoft/cascadia-code) everywhere by default, dark first, light just as polished.

No libgit2 and no dependencies: Fourchette drives the `git` binary through stable, machine-readable formats.

## Install

**[Download Fourchette for macOS](https://github.com/dovatgabriel/fourchette/releases/latest/download/Fourchette.dmg)** (macOS 14 or later, Apple silicon and Intel)

1. Open `Fourchette.dmg`.
2. Drag **Fourchette** onto **Applications**.
3. Launch it from Applications or Spotlight.

Or with [Homebrew](https://brew.sh), which also installs the `fourchette` command and updates the app with `brew upgrade`:

```sh
brew tap dovatgabriel/fourchette https://github.com/dovatgabriel/fourchette
brew trust dovatgabriel/fourchette
brew install --cask fourchette
```

Installed this way, update with `brew upgrade` rather than the app's **Update** button, which opens the DMG and leaves Homebrew on the old version. If you already clicked **Install the fourchette Command**, remove that link first (`rm "$(which fourchette)"`): Homebrew won't overwrite it.

The app is signed with a Developer ID and notarized by Apple, so it opens without any warning. Fourchette uses the `git` that ships with macOS (`/usr/bin/git`); if it isn't installed yet, macOS offers to install the Command Line Tools the first time.

## In the terminal

The same app runs full screen in a terminal: history and diffs, local changes (stage by file, hunk or line, commit), branches, tags and stashes, pull/merge requests and issues, CI/CD with job logs, the AI review and accounts. It shares the Mac app's settings and accounts.

1. In Fourchette, open **Settings → About** and click **Install the fourchette Command** (already done by Homebrew).
2. In a terminal, run `fourchette` inside a repository to open it, or in a folder of repositories to pick them and open each in a tab.

Press <kbd>?</kbd> for every key. Commit messages, comments and new issues open in your `$EDITOR`, like `git commit`.

| Key | Action |
| --- | --- |
| <kbd>1</kbd>…<kbd>7</kbd> | Local changes, History, Requests, Issues, CI/CD, Review, Accounts |
| <kbd>Tab</kbd> / <kbd>←</kbd> <kbd>→</kbd> | Sidebar, list, detail |
| <kbd>↩</kbd> | Actions on the selected item |
| <kbd>F</kbd> <kbd>U</kbd> <kbd>P</kbd> | Fetch, pull, push |
| <kbd>⌃</kbd><kbd>T</kbd> <kbd>⌃</kbd><kbd>W</kbd> <kbd>{</kbd> <kbd>}</kbd> | Open, close, switch tabs (started outside a repository) |
| <kbd>?</kbd> / <kbd>q</kbd> | All keys / quit |

## Keyboard

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd><kbd>O</kbd> | Open repository |
| <kbd>⌘</kbd><kbd>W</kbd> | Close tab |
| <kbd>⌘</kbd><kbd>F</kbd> | Filter commits |
| <kbd>⌘</kbd><kbd>↩</kbd> | Commit (in Local Changes) |
| <kbd>↑</kbd> <kbd>↓</kbd> | Previous / next commit |
| <kbd>⌘</kbd><kbd>B</kbd> | Show / hide commit detail |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>M</kbd> | Open commit in a new window |
| <kbd>⌃</kbd><kbd>⌘</kbd><kbd>S</kbd> | Show / hide sidebar |

## Development

```sh
swift build
swift test
```

### Run from source

```sh
swift run Fourchette                   # opens the welcome screen
swift run Fourchette ~/code/my-repo    # opens that repository
swift run Fourchette --tui             # the terminal version, here
```

### Build the app and DMG

Requires macOS 14+ and Xcode 16+ (or the matching Command Line Tools with Swift 6).

```sh
git clone https://github.com/dovatgabriel/fourchette.git
cd fourchette
scripts/make-dmg.sh      # → build/Fourchette.dmg
```

`scripts/bundle.sh` builds just `build/Fourchette.app`. Shipping a new version: see [RELEASING.md](RELEASING.md). Without a Developer ID certificate the app is ad-hoc signed: fine on the Mac that built it.


| Path | What lives there |
| --- | --- |
| `Sources/GitKit` | `GitClient` (the only code that runs `git`), porcelain parsers, models, graph layout. No UI. |
| `Sources/Fourchette` | The SwiftUI app. Every color, spacing, radius, font and duration comes from `Theme.swift`. |
| `Tests/GitKitTests` | Parser tests on fixtures, graph layout tests, `GitClient` tests against a real repository. |
| `scripts/` | Test repository builders (`make-test-repo.sh`, `make-big-repo.py`), fixtures, icon, app bundle and DMG. |
| `DECISIONS.md` | Why things are the way they are. |

## Credits

- [Cascadia Code](https://github.com/microsoft/cascadia-code) by Microsoft, bundled under the [SIL Open Font License 1.1](Sources/Fourchette/Resources/Fonts/CascadiaCode-OFL.txt).
- Inspired by [Fork](https://git-fork.com) and [SourceGit](https://github.com/sourcegit-scm/sourcegit).

## License

[MIT](LICENSE)
