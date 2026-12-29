# Windows releases

`.github/workflows/windows-build.yml` builds and tests BeepBar for Windows. `release.yml` signs and publishes it with the macOS app (stable), `windows-release.yml` makes test builds.

## Channels

| | `stable` | `dev` (test builds, #475) |
|---|---|---|
| Source | a commit on `main` | any branch, usually `dev` |
| Starts | a push to `main` that changes what either app ships (#945); fallback: by hand | by hand only |
| Version | the release's, the same on both platforms | `0.<1 + run // 65536>.<run % 65536>`, from the workflow run number |
| Where | the release `v<version>`, with the macOS DMG | artifacts of the workflow run, kept 14 days: no release, tag or feed (#976) |
| Updates itself | yes, from the latest release | never (`BeepBarUpdateFeed` is `none`) |
| Architectures | x64, arm64 | x64; arm64 with `arm64` ticked |

- **Why 0.x.** MSI versions are three numbers and Windows Installer compares nothing else. The run number only grows, and major 0 keeps every test build below every stable version, so a stable MSI always installs over a test build and never the other way round. To test a build over a stable one, uninstall BeepBar first (the sign-in is removed, settings and files stay).
- A test build is not release-ready and may carry changes not in any changelog.

## Principles

- **Not code-signed.** No Authenticode certificate, now or later. Update integrity comes from the EdDSA signature that WinSparkle checks, the same scheme Sparkle uses on macOS.
- **GitHub Releases only.** No winget, Scoop or store packages.
- **Updates without friction.** WinSparkle (0.9.0 or later, EdDSA support) reads the signed appcast and installs in place, as Sparkle does on macOS.

## What a release contains

| Stable (`v<version>`) | Test build (artifacts) | Content |
|---|---|---|
| `BeepBar-windows-x64.msi` | `BeepBar-<version>-windows-x64.msi` | Per-user installer |
| `BeepBar-windows-arm64.msi` | `BeepBar-<version>-windows-arm64.msi` (not in most) | The same for ARM64 |
| `appcast-windows.xml` | | WinSparkle feed: one item per architecture (`sparkle:os="windows-x64"` / `"windows-arm64"`), each with `sparkle:edSignature` and `length` |
| `ffmpeg-source-windows.tar.gz` | `ffmpeg-source.tar.gz` | FFmpeg source and build script (LGPL) |
| `BeepBar.dmg` (and its copy `00-Beepbar.dmg`), `appcast.xml`, `ffmpeg-source.tar.gz` | | The macOS app, its Sparkle feed and FFmpeg source |

Stable names have no version, so `releases/latest/download/<name>` always serves the newest release. The appcasts point to `releases/download/v<version>/`, never to `latest`. Never rename `appcast.xml` or `appcast-windows.xml`: installed apps read them. The DMG was `00-Beepbar.dmg` up to 4.1.0; installed Macs take its URL from the appcast. From 4.1.1 the release also holds a copy under that old name, for links already published; a later version may drop it.

## Feeds (#976)

| Installed app | Reads |
|---|---|
| macOS | `releases/latest/download/appcast.xml` |
| Windows from 4.1.1 | `releases/latest/download/appcast-windows.xml` |
| Windows 4.1.0 | `releases/download/windows-feed/appcast-windows.xml` |
| Windows test builds published before 4.1.1 | `releases/download/windows-dev-feed/appcast-windows.xml` |

- A publication updates `windows-feed` after the version's release is public, never with an older version. `windows-dev-feed` gets one last stable version, the first from 4.1.1 on, so that those test builds move to stable and read the latest release from then on.
- The publisher never creates a feed release: deleting one retires it for good, re-runs included. Deleting `windows-feed` cuts off the 4.1.0 copies that have not updated yet: when to do it is Tom's decision.
- The feed URL is compiled into the app (`BeepBarUpdateFeed`); `scripts/windows/check-release-app.ps1` checks it.
- No numbered release is ever deleted.
- Macs on 2.0.31–2.0.42 read a feed that no longer exists and are updated by hand.

Each build job installs, launches, upgrades and uninstalls its MSI before uploading it. The update from one version to the next through WinSparkle is tested on the release pull request when the updater changed, and by `windows-installer.yml` by hand (`scripts/windows/smoke-update.ps1`).

A stable build also upgrades the **published previous release**, with a profile, to its MSI through that release's own `BeepBarUpdate.exe` (`scripts/windows/smoke-upgrade.ps1`). `scripts/windows/previous-release.json` names that release and the SHA-256 of its two MSIs: after each stable release, set it to the new one (`gh api repos/tommaso-vaccari/BeepBar/releases/tags/v<version> --jq '.assets[] | [.name,.digest] | @tsv'`).

The feeds are **pre-releases and never "latest"**: both apps read their appcast from the latest release, so any other release marked latest would cut them off from updates. Publication checks "latest".

## Signing key (secret to set)

The Windows feed is signed with the **same EdDSA key as macOS**. The public key is `SUPublicEDKey` in `App/Info.plist`, and the Windows app embeds it (`BeepBarUpdateKey` in `BeepBar.App.csproj`).

| Repository secret | Value |
|---|---|
| `SPARKLE_PRIVATE_KEY` | Signs the macOS and the Windows feeds (`ci.yml` passes it to `release.yml`; the pull request builds never get it). The base64 private key exported by Sparkle's `generate_keys -x <file>`. |

No new secret is needed. The private key never enters the repository. Only `release.yml` on `main` uses it; dry runs sign with an ephemeral key.

Two checks run before anything is published:

- The key must be a 32-byte Ed25519 seed (44 base64 characters), the format Sparkle 2's `generate_keys` creates. A legacy Sparkle 1 key (96 bytes, 128 characters) is refused: it can only be read by Sparkle's own `sign_update`. If this happens, the signing step has to move to a macOS runner that uses `sign_update`. Do **not** generate a new key, because installed Macs only accept the current one.
- The public key derived from the secret must equal `SUPublicEDKey`. A wrong or rotated secret therefore fails the run instead of publishing updates that no installed app would accept.

## How to release

Releasing a stable version is the user's decision alone, and that decision is the merge into `main`. Merge `dev` into `main` **only with a merge commit**: after a squash or a rebase `main` does not hold the commit the files were built from, and the release stops. Test builds are started by hand when a tester needs one (below); nothing publishes them on a push.

First the full gate must be green on the `dev` head ([what it runs](../../docs/ci.md#full-gate-of-dev)). The release runs no test and stops when the files of `main` did not pass it.

The release is compiled once, on the `dev` → `main` pull request, and published from those files (#945, #956).

1. **On the pull request** (`release-pr.yml`), once it is not a draft: `scripts/tested_tree.py require` (these files passed the gate), then `release-build.yml` computes the version and builds the DMG and the two MSIs from the head of `dev` into the artifact `build-<tree>-<version>`, kept 30 days, with the SHA-256 of each file. It has no signing key. The required check `Test` passes only when the files exist. A reopened pull request, or a push that changes no file, reuses them. A PR from a fork, or from another branch, never builds.
2. **On the push to `main`** (`release.yml`), when it changes what either app ships (`.github/release-paths.yml`): nothing is compiled. It takes the files only from a green `Release PR` run on `dev` of this repository, built from a commit that `main` holds, checks the version and the SHA-256, signs both appcasts over those bytes, and `scripts/publish_release.py` creates `v<version>` as a draft, attaches every file, makes it public and "latest" in one edit, then updates the [old feeds](#feeds-976).

About 3 minutes from merge to published (estimate until the first release). Releases run one at a time (`concurrency` with `queue: max`).

**Updater test.** When the updater, the installer, their scripts, the FFmpeg build or the package versions changed since the last `v*` tag, both Windows builds of the pull request also update one test build to the next through WinSparkle (`smoke-update.ps1`). It does not run with a normal user's rights (the runner is elevated), so it cannot catch #922; the `asInvoker` check in `build-msi.ps1` does.

**Before merging into `main`:** move both changelogs' entries under dated headings. `CHANGELOG.md` needs a new dated section for every release, also for a fix that concerns Windows alone. `CHANGELOG-windows.md` needs one only if Windows changed. A second release of one day says its version in the heading (`## 2026-12-29 (4.1.1)`), so the older link keeps its anchor. Each new dated section starts with `### In short` and one sentence of at most 200 characters, which is all the release notes say: without it the dev gate fails (`script-tests.sh`), and so does the release PR in its `Version` job, before anything is compiled.

**If the pull request's check is red** because the gate had not finished, the gate re-runs it when it passes; its own failures are re-run from the pull request.

**If the release run fails**, use **Re-run failed jobs**: it keeps the version and the signed files, deletes a half-made draft, and after publication only finishes the old feeds (after checking that the release holds exactly the files of the run). **Re-run all jobs** stops at a release that is already public. If `main` has since gained changes to the workflows, GitHub can refuse the tag (403/404 on "create release"): the next push releases, or use the fallback.

**By hand (fallback)**, when the run on `main` stops because the files are missing, expired or of another version, or cannot be re-run: **Actions → CI → Run workflow** on `main` with `release` ticked. It checks the gate, reuses the files if they are still good, builds them on `main` otherwise, and refuses a commit that is already released. Without `release` it publishes nothing.

**Dry run:** **Actions → CI → Run workflow** on any branch with `dry_run` ticked runs `release-build.yml` and signs with a throwaway key, with no write access. The run's summary lists the files and shows the notes.

A test build by hand: **Actions → Windows test build → Run workflow** on the branch to try; download the MSI from the run's artifacts.
