# Windows releases

`.github/workflows/windows-build.yml` builds, tests and signs BeepBar for Windows. `release.yml` publishes it with the macOS app (stable), `windows-release.yml` publishes test builds.

## Channels

| | `stable` | `dev` (test builds, #475) |
|---|---|---|
| Source | a commit on `main` | `dev` |
| Starts | a push to `main` that changes what either app ships (#945); fallback: by hand | every push to `dev` that changes the package; also by hand |
| Version | the release's, the same on both platforms | `0.<1 + run // 65536>.<run % 65536>`, from the workflow run number |
| Tag | `v<version>`, with the macOS DMG (`windows-v*` up to 4.1.0) | `windows-dev-v<version>` |
| Feed release | `windows-feed` | `windows-dev-feed` |
| Architectures | x64, arm64 | x64; arm64 only by hand with `arm64` ticked |
| Kept | all | the newest 5 (`windows_release.py prune`, which matches `windows-dev-v0.*` tags only) |

- **Why 0.x.** MSI versions are three numbers and Windows Installer compares nothing else. The run number only grows, and major 0 keeps every test build below every stable version, so a stable MSI always installs over a test build and never the other way round.
- **Moving to stable.** A stable publication also writes its appcast to `windows-dev-feed`. Testers are offered the stable version, and its app reads `windows-feed`: they have left the test channel. A feed never moves to a lower version, so test builds published after that are not offered to anyone who reads the feed.
- **After the first stable release** a test build cannot update or install over a stable one. To test one, uninstall BeepBar first (the sign-in is removed, settings and files stay).
- A test build of `dev` is not release-ready and may carry changes not in any changelog. Its release page asks testers to open an issue with the version number.
- The `windows-dev-*` tags point at `main`, not at the built commit: GitHub does not let the workflow token tag a commit whose workflow files differ from `main`'s. The release notes link the commit that was built (the source archives GitHub attaches to the release are `main`'s).
- arm64 testers: an x64-only publication replaces the feed, so an arm64 test build is offered updates only by runs that built arm64.

## Principles

- **Not code-signed.** No Authenticode certificate, now or later. Update integrity comes from the EdDSA signature that WinSparkle checks, the same scheme Sparkle uses on macOS.
- **GitHub Releases only.** No winget, Scoop or store packages.
- **Updates without friction.** WinSparkle (0.9.0 or later, EdDSA support) reads the signed appcast and installs in place, as Sparkle does on macOS.

## What a release contains

| Stable (`v<version>`) | Test build (`windows-dev-v<version>`) | Content |
|---|---|---|
| `BeepBar-windows-x64.msi` | `BeepBar-<version>-windows-x64.msi` | Per-user installer |
| `BeepBar-windows-arm64.msi` | `BeepBar-<version>-windows-arm64.msi` (not in most) | The same for ARM64 |
| `appcast-windows.xml` | `appcast-windows.xml` | WinSparkle feed: one item per architecture (`sparkle:os="windows-x64"` / `"windows-arm64"`), each with `sparkle:edSignature` and `length` |
| `ffmpeg-source-windows.tar.gz` | `ffmpeg-source.tar.gz` | FFmpeg source and build script (LGPL) |
| `00-Beepbar.dmg`, `appcast.xml`, `ffmpeg-source.tar.gz` | | The macOS app, its Sparkle feed and FFmpeg source |

Stable names have no version, so `releases/latest/download/<name>` always serves the newest release. The appcasts point to `releases/download/v<version>/`, never to `latest`. Never rename `00-Beepbar.dmg` or `appcast.xml`: installed Macs read them.

Installed Windows apps read the feed from `releases/download/<feed release>/appcast-windows.xml`. A feed release is a fixed pre-release holding only that file; publications replace it after the version's own release is public, and never with an older version. The feed URL is compiled into the app (`BeepBarUpdateFeed`); `scripts/windows/check-release-app.ps1` checks it against the channel.

Each build job installs, launches, upgrades and uninstalls its MSI before uploading it. The update from one version to the next through WinSparkle is tested by `windows-installer.yml` (`scripts/windows/smoke-update.ps1`).

The feeds and test builds are **pre-releases and never "latest"**: the macOS feed is `releases/latest/download/appcast.xml`, so any other release marked latest would cut every Mac off from updates. Both publish paths check "latest". The `windows-` prefix also keeps these tags out of the `v*` lookup that numbers releases.

## Signing key (secret to set)

The Windows feed is signed with the **same EdDSA key as macOS**. The public key is `SUPublicEDKey` in `App/Info.plist`, and the Windows app embeds it (`BeepBarUpdateKey` in `BeepBar.App.csproj`).

| Repository secret | Value |
|---|---|
| `SPARKLE_PRIVATE_KEY` | Signs the macOS and the Windows feeds (`ci.yml` passes it to `release.yml`). The base64 private key exported by Sparkle's `generate_keys -x <file>`. |

No new secret is needed. The private key never enters the repository. The workflow uses it only on `dev`, on `main` or to publish; pull requests and dry runs of other branches sign with an ephemeral key.

Two checks run before anything is published:

- The key must be a 32-byte Ed25519 seed (44 base64 characters), the format Sparkle 2's `generate_keys` creates. A legacy Sparkle 1 key (96 bytes, 128 characters) is refused: it can only be read by Sparkle's own `sign_update`. If this happens, the signing step has to move to a macOS runner that uses `sign_update`. Do **not** generate a new key, because installed Macs only accept the current one.
- The public key derived from the secret must equal `SUPublicEDKey`. A wrong or rotated secret therefore fails the run instead of publishing updates that no installed app would accept.

## How to release

Releasing a stable version is the user's decision alone, and that decision is the merge into `main`. Test builds need no action: they publish on their own from `dev`.

First the full gate must be green on the `dev` head ([what it runs](../../docs/ci.md#full-gate-of-dev)). The release runs no test and stops when the files of `main` did not pass it.

A push to `main` that changes what either app ships (`production` in `ci.yml`) runs one chain (#945):

1. `scripts/tested_tree.py require`: these files passed the gate, or nothing else runs.
2. `release-build.yml`: the version, computed once, then the DMG and the two MSIs from the same commit, then the assembled files and notes (artifact `release`).
3. `release.yml`: `scripts/publish_release.py` creates `v<version>` as a draft, attaches every file, makes it public and "latest" in one edit, then updates `windows-feed` and `windows-dev-feed`.

Nothing is public until all of it is built. Releases run one at a time (`concurrency` with `queue: max`).

**Before merging into `main`:** move both changelogs' entries under dated headings. `CHANGELOG.md` needs a new dated section for every release, also for a fix that concerns Windows alone. `CHANGELOG-windows.md` needs one only if Windows changed.

**If the run fails**, use **Re-run failed jobs**: it keeps the version and the files already built, deletes a half-made draft, and after publication only finishes the feeds (after checking that the release holds exactly the files of the run). **Re-run all jobs** stops at a release that is already public. If `main` has since gained changes to the workflows, GitHub can refuse the tag (403/404 on "create release"): the next push releases, or use the fallback.

**By hand (fallback)**, when no run of the head of `main` can be re-run: **Actions → CI → Run workflow** on `main` with `release` ticked. It runs the same chain with the same gate check, and refuses a commit that is already released. Without `release` it publishes nothing.

**Dry run:** a pull request that touches the release tooling runs `release-build.yml`, with throwaway keys and no write access. The run's summary lists the files and shows the notes.

A test build by hand: **Actions → Windows Release → Run workflow** on `dev` with `publish` ticked (without it, artifacts only, from any branch). Two publications never run at the same time, and a newer push to `dev` replaces the queued run, never the running one.
