<p align="center">
  <img src="docs/images/readme/icon.png" width="112" alt="BeepBar icon">
</p>

<h1 align="center">BeepBar</h1>

<p align="center"><strong>Your courses, up to date. Your edits, safe.</strong><br>
A featherlight native Mac app for WeBeep and Moodle.</p>

<p align="center">
  <a href="https://github.com/tommaso-vaccari/BeepBar/releases/latest/download/00-Beepbar.dmg"><strong>Download for Mac</strong></a> ·
  <a href="https://www.tommasovaccari.com/beepbar/en">Website</a> ·
  <a href="CHANGELOG.md">What's new</a>
</p>

<p align="center">
  <a href="https://github.com/tommaso-vaccari/BeepBar/releases/latest"><img src="https://img.shields.io/github/v/release/tommaso-vaccari/BeepBar?label=release" alt="Latest release"></a>
  <a href="https://github.com/tommaso-vaccari/BeepBar/releases"><img src="https://img.shields.io/github/downloads/tommaso-vaccari/BeepBar/00-Beepbar.dmg?label=downloads&displayAssetName=false" alt="DMG downloads"></a>
  <a href="https://github.com/tommaso-vaccari/BeepBar/actions/workflows/ci.yml?query=branch%3Amain"><img src="https://img.shields.io/github/actions/workflow/status/tommaso-vaccari/BeepBar/ci.yml?branch=main&event=push&label=CI" alt="CI status on main"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-black?logo=apple" alt="macOS 14 or later, Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/tommaso-vaccari/BeepBar" alt="MIT license"></a>
</p>

<p align="center">Free and open source</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/readme/home-dark.png">
    <img src="docs/images/readme/home-light.png" alt="The BeepBar Home window, with this week's lectures and new materials" width="880">
  </picture>
</p>

## Why BeepBar

- **Your course files, in Finder.** Every course gets its own folder and stays in sync by itself, manually or on a schedule. No more downloading files one by one.
- **Your notes are never overwritten.** Annotate a slide PDF and keep it: when the instructor updates the file, BeepBar asks instead of replacing your copy. No more renaming files to protect them.
- **Lectures in the app.** Polimi recordings play in a native player with speed control, Picture in Picture and clearer lecturer audio. BeepBar remembers where you stopped.
- **Your week at a glance.** Lay out courses by week, as a mosaic or as the whole semester, and see what's left to watch.
- **Barely there.** 21 MB with only the menu bar icon, 0.02% CPU at idle, 192 ms to launch. Written in Swift for Apple Silicon, with no Electron.
- **Ready for agents.** A built-in terminal API with JSON output lets scripts and AI agents run and check syncs for you.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/readme/gallery-dark.png">
    <img src="docs/images/readme/gallery-light.png" alt="Course, Lecture and What's New screens" width="880">
  </picture>
</p>

## Install

1. [Download Beepbar.dmg](https://github.com/tommaso-vaccari/BeepBar/releases/latest/download/00-Beepbar.dmg) and drag BeepBar into **Applications**.
2. Open it once, then choose **Open Anyway** in **System Settings › Privacy & Security**. BeepBar is free and independent, so it is not notarized by Apple.
3. Sign in to your university and choose where to keep your courses. A short tour shows you around.

Updates arrive automatically and are signed. If macOS still blocks the app:

```sh
xattr -dr com.apple.quarantine /Applications/Beepbar.app
```

## Where it works

| Platform | University | Files | Lecture recordings |
|---|---|:---:|:---:|
| WeBeep | Politecnico di Milano | ✓ | ✓ |
| Moodle | Università di Padova (every Moodle area) | ✓ | — |

**Coming soon:** more universities, a Windows app, lecture transcripts and an MCP integration.

## An update never erases your work

For every file BeepBar remembers what it last downloaded and compares it with your copy and the online one:

| What happened | What BeepBar does |
|---|---|
| A new file appears online | Downloads it into the course folder |
| Only the online version changed | Replaces your copy, which you never touched |
| Only you changed the file | Keeps your copy |
| You both changed it | Keeps both and asks you under **What's New › To Resolve** |
| The instructor moved a file | Moves it on your Mac too, or asks if you changed it |
| The instructor removed a file | Asks you; nothing is deleted automatically |

Downloads are installed atomically, so a crash, a closed lid or a lost connection never leaves a half-written file. Read the [sync contract](docs/sync-behavior.en.md) for every case.

## For scripts and agents

```sh
beepbar doctor        # Is BeepBar ready? If not, what is the next step?
beepbar sync --wait   # Sync now and return that run's outcome
```

Every response is JSON, with meaningful exit codes. Agents can see your conflicts but never resolve them. See the [terminal API reference](docs/cli.md).

## FAQ

<details><summary><strong>Is it really free?</strong></summary>

Yes. BeepBar is free and open source under the MIT license.
</details>

<details><summary><strong>Where do my credentials go?</strong></summary>

You sign in on your university's own page in the browser. BeepBar keeps only the resulting token, in a file on your Mac that only your user can read.
</details>

<details><summary><strong>Does BeepBar collect data about me?</strong></summary>

No. There is no telemetry. BeepBar talks only to your university's platform and to GitHub for updates.
</details>

<details><summary><strong>Does it work on Windows?</strong></summary>

Not yet. A Windows app is in progress.
</details>

More answers on the [website](https://www.tommasovaccari.com/beepbar/en#faq).

## Contributing

```sh
swift test
```

Development PRs target `dev`; see [development and verification](AGENTS.md). Bugs and ideas go in [issues](https://github.com/tommaso-vaccari/BeepBar/issues).

---

Made by **Tommaso Vaccari** and **Tommaso Zanatta**. [MIT](LICENSE). Builds with enhanced audio include [FFmpeg](https://ffmpeg.org/) (LGPL 2.1 or later); its source is on each [release page](https://github.com/tommaso-vaccari/BeepBar/releases). Not affiliated with Politecnico di Milano, Università di Padova or WeBeep.
