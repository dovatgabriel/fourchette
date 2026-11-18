<p align="center">
  <img src="Assets/AppIcon.svg" width="128" height="128" alt="Fourchette app icon">
</p>

<h1 align="center">Fourchette</h1>

<p align="center">
  A quiet, native Git client for macOS.<br>
  The content is the star: commits and diffs up front, the interface out of the way.
</p>

<p align="center">
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?style=flat-square">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-111?style=flat-square">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-111?style=flat-square">
</p>

---

## Features

- **Commit graph** with calm, desaturated lanes, hollow merge nodes and branch/tag badges. Stays fluid on 50,000+ commits (paged loading, virtualized rows).
- **Commit detail**: message, metadata, compact file tree, unified or side-by-side diff with light syntax tinting. Opens in its own window with <kbd>⇧</kbd><kbd>⌘</kbd><kbd>M</kbd>.
- **Local changes**: stage, unstage and discard files (discard always asks first).
- **Search** commits by message, author or hash.
- **Tabs** for several repositories, recent repositories, drag a folder onto the window to open it.
- **Live refresh**: the app follows changes on disk through FSEvents.
- **Typography you choose**: [Cascadia Code](https://github.com/microsoft/cascadia-code) everywhere by default, dark first, light just as polished.

No libgit2 and no dependencies: Fourchette drives the `git` binary through stable, machine-readable formats.

## Install

### From a DMG

1. Build the disk image (see below), or grab one from the releases if there is one.
2. Open `Fourchette-<version>.dmg` and drag **Fourchette** onto **Applications**.
3. The app is ad-hoc signed, not notarized. On first launch on a Mac that didn't build it, macOS blocks it: open **System Settings → Privacy & Security** and click **Open Anyway**. Or clear the quarantine flag:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Fourchette.app
   ```

### Build the DMG yourself

Requires macOS 14+ and Xcode 16+ (or the matching Command Line Tools with Swift 6).

```sh
git clone <this repo> fourchette
cd fourchette
scripts/make-dmg.sh              # → build/Fourchette-0.1.0.dmg
VERSION=0.2.0 scripts/make-dmg.sh
```

`scripts/bundle.sh` builds just `build/Fourchette.app` if you don't need the disk image.

### Run from source

```sh
swift run Fourchette                   # opens the welcome screen
swift run Fourchette ~/code/my-repo    # opens that repository
```

## Keyboard

| Shortcut | Action |
| --- | --- |
| <kbd>⌘</kbd><kbd>O</kbd> | Open repository |
| <kbd>⌘</kbd><kbd>W</kbd> | Close tab |
| <kbd>⌘</kbd><kbd>F</kbd> | Filter commits |
| <kbd>↑</kbd> <kbd>↓</kbd> | Previous / next commit |
| <kbd>⌘</kbd><kbd>B</kbd> | Show / hide commit detail |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>M</kbd> | Open commit in a new window |
| <kbd>⌃</kbd><kbd>⌘</kbd><kbd>S</kbd> | Show / hide sidebar |

## Development

```sh
swift build
swift test
```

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
