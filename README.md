# BeepBar

[![CI](https://github.com/tommaso-vaccari/BeepBar/actions/workflows/ci.yml/badge.svg)](https://github.com/tommaso-vaccari/BeepBar/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/tommaso-vaccari/BeepBar?label=release)](https://github.com/tommaso-vaccari/BeepBar/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/tommaso-vaccari/BeepBar/total)](https://github.com/tommaso-vaccari/BeepBar/releases)
[![Website](https://img.shields.io/badge/website-BeepBar-1677ff)](https://www.tommasovaccari.com/beepbar)

**[Visit the BeepBar website](https://www.tommasovaccari.com/beepbar)** · **[Download the latest release](https://github.com/tommaso-vaccari/BeepBar/releases/latest)**

Has another syncing app ever **overwritten your annotated slides**? Tired of **renaming files** just to stop them from being replaced? Looking for a syncing app that's **super lightweight** and feels **native** to your macOS environment?

BeepBar solves exactly that. It never overwrites your local work: take notes directly on a slide PDF, or edit a file on iPad/Mac after downloading it, and that copy is preserved instead of being silently replaced when your university platform publishes an update. Built specifically for Apple Silicon, it stays native and ultra-lightweight in the background.

## TL;DR / Install

1. [Download Beepbar.dmg](https://github.com/tommaso-vaccari/BeepBar/releases/latest/download/00-Beepbar.dmg), double-click it, then drag BeepBar into Applications. This link always points to the newest release, built automatically from `main`.
2. On first launch, right-click BeepBar and choose **Open**. If macOS blocks it, go to **System Settings > Privacy & Security** and choose **Open Anyway**.
3. Open BeepBar from the menu bar, sign in to WeBeep or Moodle in the browser, and choose the local sync folder.

`Beepbar.dmg` is ad-hoc signed so macOS can verify its integrity, but it is not Developer ID signed or notarized because this project does not use an Apple Developer account. The initial Gatekeeper step in step 2 is therefore expected. If it still blocks the app after moving it into Applications, use this fallback:

```sh
xattr -dr com.apple.quarantine /Applications/Beepbar.app
```

If you're updating from an older version that stored your token in the macOS Keychain, macOS may ask for **Keychain access** once — BeepBar reads that old token a single time to move it into its new local storage, then never touches the Keychain again. Click **Allow**; this only happens once, during that one update.

## How to Use It

BeepBar 4.0 opens a short tour on first launch. Press **Esc** to skip it or choose **Help › BeepBar Tour** to replay it.

- **Home** shows your synced courses. In **View › Course Layout**, choose one card per course, Week, Mosaic or The semester.
- **Courses** appear in the sidebar. Open a course to browse its materials and lessons. Each synced course has its own folder on your Mac. Press **⌘F** to search courses, lessons and files.
- **Watchlist** keeps your saved lectures together. With a Polimi account, you can play recordings directly in BeepBar.
- **Sync** from the menu bar or press **⌘R** in the app. Choose an automatic schedule in **Settings › Sync**.
- **What’s New** lists new and updated files. If you and your instructor both changed a file, choose which copy to keep under **To Resolve**. See [How the three-way sync works](#how-the-three-way-sync-works).
- **Settings › Appearance** lets you choose from six palettes or create your own.

## Why BeepBar

I wanted something built specifically for macOS: a small app that stays in the menu bar, does not keep a window open, and avoids aggressive background polling. It should be responsive when I need it and quiet when I leave it running throughout the day.

In our [December 2026 macOS measurements](https://github.com/tommaso-vaccari/BeepBar/issues/440), BeepBar launched in 192 ms. At idle, it used about 21 MB of memory with only the menu bar icon visible, 99 MB with the window minimized and 185 MB with the window open. Usage varies with your Mac and workload.

## Agent ready

**Unreleased** — available on `dev`, coming in the next release.

BeepBar ships with a terminal API built into the app, so an AI agent or any script can drive it on your behalf: start a sync, wait for its outcome, see which files arrived, list courses, pending conflicts and lecture recordings. No extra install, no server, no API key — the CLI is the app itself.

```sh
# Optional: a short `beepbar` command (Settings > Terminal shows this command for where
# BeepBar is installed; it asks you to move the app to Applications first if it runs from a
# disk image or Downloads)
mkdir -p ~/.local/bin && ln -sf /Applications/Beepbar.app/Contents/MacOS/Beepbar ~/.local/bin/beepbar

beepbar doctor                 # Is BeepBar ready? If not, what is the next step?
beepbar sync --wait            # Sync now and return that run's outcome
beepbar changes --run RUN_ID   # Which files were added, updated or moved
beepbar recordings             # Recordings already known to the app, with watch progress
```

Built for agents, not just humans:

- **Machine-readable by design**: every response is a single JSON object with a `schemaVersion`, string IDs, UTC dates, error codes under `error.code`, and paginated lists.
- **Self-describing**: `beepbar capabilities` reports the app version, the command syntax and the limits, and `beepbar doctor` names the first missing prerequisite, so an agent can find its way without reading the docs.
- **Meaningful exit codes**: success, blocked, invalid arguments, finished with conflicts or failures, and cancelled are each distinguishable without parsing the output.
- **Safe to hand over**: the CLI talks to the running BeepBar (launching it into the menu bar if needed) and syncs with exactly the same rules as **"Sincronizza ora"**. Conflict choices always stay with you — an agent can see your conflicts, never resolve them — so your local work stays protected.

See the [terminal API reference](docs/cli.md) for every command, field and exit code.

## Features

- Menu-bar app with clear sync status and contextual actions
- [Agent ready](#agent-ready): a built-in terminal API with JSON output, so scripts and AI agents can run and check syncs for you
- Browser-based login for supported university platforms, with the token stored locally in a permissions-locked file (not the macOS Keychain, so it isn't tied to build-to-build signature changes)
- Manual or configurable automatic sync
- Opens at login by default, so scheduled syncs resume after a restart (switch it off in Impostazioni)
- Controlled parallel downloads, byte-level progress, and real cancellation
- Selectable sync root and editable course-folder names
- Lecture recordings for Polimi courses: play them in a native player (or the browser), keep your place, track what you've watched, and save lectures to a Watchlist. Videos are streamed, never downloaded
- [Three-way sync](#how-the-three-way-sync-works) backed by SQLite, atomic staging, and explicit conflict resolution
- [Automatic update checks](#auto-updates) via Sparkle, on by default and checked against a signed appcast

## How the three-way sync works

BeepBar keeps a local SQLite baseline for every synced file: the hash and revision it had the moment it was last written to disk. On each sync it compares three states — the baseline, the current local file, and the current remote file:

- **Only the remote changed** → the new version is downloaded and replaces the local copy.
- **Only the local file changed** (you annotated a slide PDF, or edited it on iPad/Mac) → your copy is left untouched, and the baseline is quietly caught up so BeepBar knows your edit is now the source of truth.
- **Both changed** → BeepBar can't safely pick a winner, so it isolates the incoming version and surfaces an explicit conflict: keep your local copy, or switch to the remote one.

Downloads are staged atomically before being installed, so an interrupted sync (crash, closed lid, lost connection) never leaves a half-written file behind.

Open conflicts show up as a badge in the menu bar and under **What’s New › To Resolve** — nothing is decided automatically. The incoming remote version is kept isolated on disk (never merged into your local file) until you pick "Mantieni locale" or "Usa versione remota" for each one; only your explicit choice determines which version is kept.

## Auto-updates

BeepBar checks for new builds via [Sparkle](https://sparkle-project.org), against an appcast published alongside every push to `main`. Automatic checks are enabled by default and run every eight hours; you can disable **"Controlla automaticamente gli aggiornamenti"** in Impostazioni or trigger a one-off check with **"Cerca aggiornamenti…"**. Every update is signed with an EdDSA key that never leaves this repo's secrets, and Sparkle verifies that signature before installing anything.

## Requirements

- macOS 14 or later
- Apple Silicon

## Development

```sh
swift test
xcodebuild -project Beepbar.xcodeproj -target Beepbar -configuration Release build CODE_SIGNING_ALLOWED=NO
bash scripts/build-ffmpeg.sh --output build/FFmpeg
bash scripts/package-release-app.sh build/Release/Beepbar.app build/FFmpeg
scripts/create-dmg.sh build/Release/Beepbar.app build/Beepbar.dmg
```

## Contributing

Development PRs target `dev`. See [development and verification](AGENTS.md).

Found a bug or have a feature request? [Open an issue](https://github.com/tommaso-vaccari/BeepBar/issues). Pull requests are welcome too.

## License

[MIT](LICENSE)

Builds with enhanced audio include [FFmpeg](https://ffmpeg.org/) under the LGPL 2.1
or later. The corresponding source and build script are available in
`ffmpeg-source.tar.gz` on each [release page](https://github.com/tommaso-vaccari/BeepBar/releases)
that includes the helper.

BeepBar is not affiliated with Politecnico di Milano or WeBeep.
