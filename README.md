<p align="center">
  <img src="docs/images/readme/icon.png" width="112" alt="BeepBar icon">
</p>

<h1 align="center">BeepBar</h1>

<p align="center"><strong>Your courses, up to date. Your edits, safe.</strong><br>
A native app for WeBeep and Moodle, on Mac and Windows.<br>
Ultra-optimised for each platform: a native interface on each, over one shared Swift core compiled to native code.</p>

<!-- Windows links name the version: Windows releases are pre-releases, so releases/latest serves only the Mac.
     Stable windows-v* releases are never deleted and the app updates itself, so an old link still works.
     Bump the links (here and under Install) after each stable Windows release: windows/release/README.md. -->
<p align="center">
  <a href="https://github.com/tommaso-vaccari/BeepBar/releases/latest/download/00-Beepbar.dmg"><strong>Download for Mac</strong></a> ·
  <a href="https://github.com/tommaso-vaccari/BeepBar/releases/download/windows-v4.1.0/BeepBar-4.1.0-windows-x64.msi"><strong>Download for Windows</strong></a> ·
  <a href="https://www.tommasovaccari.com/beepbar/en">Website</a> ·
  <a href="CHANGELOG.md">What's new</a>
</p>

<p align="center">
  <a href="https://github.com/tommaso-vaccari/BeepBar/releases/latest"><img src="https://img.shields.io/github/v/release/tommaso-vaccari/BeepBar?label=Mac%20release" alt="Latest Mac release"></a>
  <a href="https://github.com/tommaso-vaccari/BeepBar/releases"><img src="https://img.shields.io/github/downloads/tommaso-vaccari/BeepBar/total" alt="Downloads"></a>
  <a href="https://github.com/tommaso-vaccari/BeepBar/actions/workflows/ci.yml?query=branch%3Amain"><img src="https://img.shields.io/github/actions/workflow/status/tommaso-vaccari/BeepBar/ci.yml?branch=main&event=push&label=CI" alt="CI status on main"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-black?logo=apple" alt="macOS 14 or later, Apple Silicon">
  <img src="https://img.shields.io/badge/Windows-11%2022H2%2B%20x64%20%7C%20Arm64-0078D4" alt="Windows 11 22H2 or later, x64 or Arm64">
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

- **Your course files, in Finder or File Explorer.** Every course gets its own folder and stays in sync by itself, manually or on a schedule. No more downloading files one by one.
- **Your notes are never overwritten.** Annotate a slide PDF and keep it: when the instructor updates the file, BeepBar asks instead of replacing your copy. No more renaming files to protect them.
- **Lectures in the app.** Polimi recordings play in a native player with speed control, a floating mini player and clearer lecturer audio. BeepBar remembers where you stopped.
- **Your week at a glance.** Lay out courses by week, as a mosaic or as the whole semester, and see what's left to watch.
- **Native and light.** No Electron: one Swift core, with a Swift interface on the Mac and a WinUI 3 interface on Windows. On a Mac: 21 MB with only the menu bar icon, 0.02% CPU at idle, 192 ms to launch.
- **Ready for agents.** A built-in command line with JSON output lets scripts and AI assistants work with your courses, within limits you control.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/readme/gallery-dark.png">
    <img src="docs/images/readme/gallery-light.png" alt="Course, Lecture and What's New screens" width="880">
  </picture>
</p>

## Install

| | Mac | Windows |
|---|---|---|
| Requires | macOS 14 or later, Apple Silicon (Intel Macs are not supported) | Windows 11 22H2 or later, x64 or Arm64 |
| Download | [00-Beepbar.dmg](https://github.com/tommaso-vaccari/BeepBar/releases/latest/download/00-Beepbar.dmg) | [Installer for x64](https://github.com/tommaso-vaccari/BeepBar/releases/download/windows-v4.1.0/BeepBar-4.1.0-windows-x64.msi) (most PCs) · [Installer for Arm64](https://github.com/tommaso-vaccari/BeepBar/releases/download/windows-v4.1.0/BeepBar-4.1.0-windows-arm64.msi) (for example Snapdragon) |

BeepBar is free and independent. It is **not code-signed**: Apple has not notarized it and Microsoft does not know its publisher, so both systems warn you the first time. Download it only from this repository.

### Mac

1. Open `00-Beepbar.dmg` and drag BeepBar into **Applications**.
2. Open it once and dismiss the warning, then choose **Open Anyway** in **System Settings › Privacy & Security**.
3. Sign in to your university and choose where to keep your courses. A short tour shows you around.

If macOS still blocks the app:

```sh
xattr -dr com.apple.quarantine /Applications/Beepbar.app
```

### Windows

1. Download the installer for your PC. If the browser holds the file back, choose to **keep** it.
2. Open it. If **Windows protected your PC** appears, choose **More info**, then **Run anyway**.
3. BeepBar installs for your user only, without administrator rights. Open it from the Start menu.
4. Sign in to your university and choose where to keep your courses. A short tour shows you around.

If **Smart App Control** blocks BeepBar, there is no "Run anyway" and no exception for a single app. You can turn it off in **Windows Security › App & browser control**, which lowers the protection of your whole PC; if you would rather not, don't install BeepBar ([Microsoft's FAQ](https://support.microsoft.com/en-us/windows/security/threat-malware-protection/smart-app-control-frequently-asked-questions)).

### Updates

Both apps update themselves from GitHub Releases: Sparkle on the Mac, WinSparkle on Windows. Each update is checked against an EdDSA signature before it is installed. On Windows BeepBar asks before installing.

## Where it works

| Platform | University | Files | Lecture recordings |
|---|---|:---:|:---:|
| WeBeep | Politecnico di Milano | ✓ | ✓ |
| Moodle | Università di Padova (every Moodle area) | ✓ | — |
| Moodle | More than 50 other Italian universities ([list](Sources/BeepbarCore/Network/MoodleSiteCatalog.swift)), Mac only for now | ✓ | — |

Politecnico di Milano and Padova work on Mac and Windows. A university is missing from the list when its Moodle does not allow apps to connect (for example Bologna's Virtuale and Milan's MyAriel). **Coming soon:** lecture transcripts.

The Windows app follows the Mac one, with these differences for now:

- Enhanced lecture audio offers **Levelled voice** only; voice isolation is Mac only.
- Course files are shown as a list with preview; the Icons, Columns and Gallery views are Mac only.
- Updates are never installed without asking.
- On the command line, listing recordings and opening a lecture are Mac only.

## An update never erases your work

For every file BeepBar remembers what it last downloaded and compares it with your copy and the online one:

| What happened | What BeepBar does |
|---|---|
| A new file appears online | Downloads it into the course folder |
| Only the online version changed | Replaces your copy, which you never touched |
| Only you changed the file | Keeps your copy |
| You both changed it | Keeps both and asks you under **What's New › To Resolve** |
| The instructor moved a file | Moves it on your computer too, or asks if you changed it |
| The instructor removed a file | Asks you; nothing is deleted automatically |

Downloads are installed atomically, so a crash, a closed lid or a lost connection never leaves a half-written file. Read the [sync contract](docs/sync-behavior.en.md) for every case.

## For scripts and agents

On the Mac, the `beepbar` command is inside the app (**Settings › Advanced › Terminal** shows how to add it to your `PATH`):

```sh
beepbar doctor        # Is BeepBar ready? If not, what is the next step?
beepbar sync --wait   # Sync now and return that run's outcome
```

With **Allow agents** turned on (off by default), an assistant can also search courses, list and download their material, choose which courses are synced and ask to enrol you, which you confirm in BeepBar. On a conflict it can only keep both versions.

On Windows the command is `beepbar-cli.exe`, and every command needs **Allow agents**:

```powershell
& "$env:LOCALAPPDATA\Programs\BeepBar\beepbar-cli.exe" sync --wait
```

Responses are JSON, with meaningful exit codes. See the [terminal API reference](docs/cli.md).

## FAQ

<details><summary><strong>Is it really free?</strong></summary>

Yes. BeepBar is free and open source under the MIT license.
</details>

<details><summary><strong>Where do my credentials go?</strong></summary>

You sign in on your university's own page in the browser. BeepBar keeps only the resulting token, on your computer: in a file that only your user can read on the Mac, encrypted for your Windows account on Windows.
</details>

<details><summary><strong>Does BeepBar collect data about me?</strong></summary>

No. There is no telemetry. BeepBar connects to your university's services (including Webex for Polimi recordings) and to GitHub for updates. On Windows, the sign-in windows use Microsoft WebView2 with SmartScreen, so Microsoft receives some data too. See the [privacy notice](docs/privacy-notice.md).
</details>

<details><summary><strong>What happens to my files if I uninstall?</strong></summary>

Your course folders stay where they are. On Windows, uninstalling removes the WeBeep sign-in but keeps your settings and the encrypted Polimi recordings session; to delete that session too, turn Recordings off or disconnect your account before uninstalling.
</details>

More answers on the [website](https://www.tommasovaccari.com/beepbar/en#faq).

## Contributing

```sh
swift test
```

Development PRs target `dev`; see [development and verification](AGENTS.md) and, for Windows, the [environment setup](windows/README.md). Bugs and ideas go in [issues](https://github.com/tommaso-vaccari/BeepBar/issues).

---

Made by **Tommaso Vaccari** and **Tommaso Zanatta**. [MIT](LICENSE). Builds with enhanced audio include [FFmpeg](https://ffmpeg.org/) (LGPL 2.1 or later); its source is on each [release page](https://github.com/tommaso-vaccari/BeepBar/releases). Not affiliated with Politecnico di Milano, Università di Padova or WeBeep.
