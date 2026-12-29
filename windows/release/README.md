# Windows releases

`.github/workflows/windows-release.yml` builds, tests, signs and publishes BeepBar for Windows.

## Channels

| | `stable` | `dev` (test builds, #475) |
|---|---|---|
| Source | a commit on `main` | `dev` |
| Starts | after each macOS release (#945); fallback: by hand, or a `windows-v*` tag | every push to `dev` that changes the package; also by hand |
| Version | the macOS release's; by hand, 1.0.0 or higher | `0.<1 + run // 65536>.<run % 65536>`, from the workflow run number |
| Tag | `windows-v<version>` | `windows-dev-v<version>` |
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

A release is tagged as in the table above and includes:

| Asset | Content |
|---|---|
| `BeepBar-<version>-windows-x64.msi` | The per-user installer (`windows/installer/README.md`) |
| `BeepBar-<version>-windows-arm64.msi` | The same for ARM64 (not in most test builds) |
| `appcast-windows.xml` | WinSparkle feed: one item per architecture (`sparkle:os="windows-x64"` / `"windows-arm64"`), each with `sparkle:edSignature` and `length` |

Installed apps read the feed from `releases/download/<feed release>/appcast-windows.xml`. A feed release is a fixed pre-release holding only that file; publications replace it after the version's own release is public, and never with an older version. The first publication creates it. If a publication fails after its release is public, use **Re-run failed jobs**: the release is left as it is and only the feeds are finished, after checking that it holds exactly the files of the run. **Re-run all jobs** builds different files and stops there. The feed URL is compiled into the app (`BeepBarUpdateFeed`); `scripts/windows/check-release-app.ps1` checks it against the channel.

Each build job installs, launches, upgrades and uninstalls its MSI before uploading it. The update from one version to the next through WinSparkle is tested by `windows-installer.yml` (`scripts/windows/smoke-update.ps1`).

Windows releases are always created as **pre-releases and never "latest"**. The macOS feed is `releases/latest/download/appcast.xml`, so a Windows release marked latest would cut every Mac off from updates. The publish job checks that "latest" did not change. The `windows-v` prefix also keeps these tags out of the `v*` lookup that numbers macOS releases.

## Signing key (secret to set)

The Windows feed is signed with the **same EdDSA key as macOS**. The public key is `SUPublicEDKey` in `App/Info.plist`, and the Windows app embeds it (`BeepBarUpdateKey` in `BeepBar.App.csproj`).

| Repository secret | Value |
|---|---|
| `SPARKLE_PRIVATE_KEY` | Already used by the macOS release (`ci.yml`). The base64 private key exported by Sparkle's `generate_keys -x <file>`. |

No new secret is needed. The private key never enters the repository. The workflow uses it only on `dev`, on `main` or to publish; pull requests and dry runs of other branches sign with an ephemeral key.

Two checks run before anything is published:

- The key must be a 32-byte Ed25519 seed (44 base64 characters), the format Sparkle 2's `generate_keys` creates. A legacy Sparkle 1 key (96 bytes, 128 characters) is refused: it can only be read by Sparkle's own `sign_update`. If this happens, the signing step has to move to a macOS runner that uses `sign_update`. Do **not** generate a new key, because installed Macs only accept the current one.
- The public key derived from the secret must equal `SUPublicEDKey`. A wrong or rotated secret therefore fails the run instead of publishing updates that no installed app would accept.

## How to release

Releasing a stable version is the user's decision alone, as on macOS, and that decision is the merge into `main`. Test builds need no action: they publish on their own from `dev`.

**Automatic (#945).** When a push to `main` has published the macOS release `v<version>`, the `Start Windows release` job of `ci.yml` dispatches this workflow on the ref `v<version>` with `channel: stable`, that version and `publish`. Both platforms are built from the same commit, under the same number, also when a fix concerns one platform. The tags (`windows-v*` and `v*`) and the workflows stay separate.

- The job ends without starting anything when `windows-v<version>` already exists, or when a manual Windows run of that commit is not finished, so re-running it is safe.
- A push to `main` that changes no path of the macOS release (`production` in `ci.yml`: for example only `windows/**` or `CHANGELOG-windows.md`) releases nothing on either platform. A fix for Windows alone ships with a dated section in `CHANGELOG.md`, which releases both.
- Nothing checks `CHANGELOG-windows.md`: write its section before merging into `main`.

**If the Windows run fails**, use **Re-run failed jobs** on it: it builds the same commit, and finishes the feeds if the release is already public.

**By hand (fallback)**, when the run never started or cannot be re-run:

1. Make sure the commit is on `main`. The workflow refuses to publish a stable version from any other commit.
2. Do one of the following, with the version of the macOS release:
   - Run **Actions → Windows Release → Run workflow** on the ref `v<version>`, enter the version and tick `publish`. Without `publish`, the run builds, signs (with the real key on `dev` or `main`) and keeps the installers and appcast as workflow artifacts (14 days), but creates no release.
   - Push the tag: `git tag windows-v<version> v<version> && git push origin windows-v<version>`. A pushed tag always publishes.

WinSparkle offers the highest compatible `sparkle:version`, so the workflow refuses a version that is not above the last `windows-v*` tag, and a manual run refuses a tag that already exists. A dry run (without `publish`) works from any branch.

After a stable release, set its version in the three Windows download links of the root `README.md` (and on the website). No URL serves "the latest Windows installer": `releases/latest` is the Mac's. Old links keep working, because stable releases are never deleted and the app updates itself.

A test build by hand: **Run workflow** on `dev` with `channel: dev`, the version empty, and `publish` ticked (without it, artifacts only, from any branch). Two publications never run at the same time, and a newer push to `dev` replaces the queued run, never the running one.
