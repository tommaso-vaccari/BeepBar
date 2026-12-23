# Windows releases

`.github/workflows/windows-release.yml` builds, tests, signs and publishes BeepBar for Windows.

## Principles

- **Not code-signed.** No Authenticode certificate, now or later. Update integrity comes from the EdDSA signature that WinSparkle checks, the same scheme Sparkle uses on macOS.
- **GitHub Releases only.** No winget, Scoop or store packages.
- **Updates without friction.** WinSparkle (0.9.0 or later, EdDSA support) reads the signed appcast and installs in place, as Sparkle does on macOS.

## What a release contains

The release is tagged `windows-v<MAJOR.MINOR.PATCH>` and includes:

| Asset | Content |
|---|---|
| `BeepBar-<version>-windows-x64.msi` | The per-user installer (`windows/installer/README.md`) |
| `BeepBar-<version>-windows-arm64.msi` | The same for ARM64 |
| `appcast-windows.xml` | WinSparkle feed: one item per architecture (`sparkle:os="windows-x64"` / `"windows-arm64"`), each with `sparkle:edSignature` and `length` |

Installed apps read the feed from `releases/download/windows-feed/appcast-windows.xml`. `windows-feed` is a fixed pre-release holding only that file; each publication replaces it after the version's own release is public, and never with an older version. The first publication creates it.

Each build job installs, launches, upgrades and uninstalls its MSI before uploading it. The update from one version to the next through WinSparkle is tested by `windows-installer.yml` (`scripts/windows/smoke-update.ps1`).

Windows releases are always created as **pre-releases and never "latest"**. The macOS feed is `releases/latest/download/appcast.xml`, so a Windows release marked latest would cut every Mac off from updates. The publish job checks that "latest" did not change. The `windows-v` prefix also keeps these tags out of the `v*` lookup that numbers macOS releases.

## Signing key (secret to set)

The Windows feed is signed with the **same EdDSA key as macOS**. The public key is `SUPublicEDKey` in `App/Info.plist`, and the Windows app embeds it (`BeepBarUpdateKey` in `BeepBar.App.csproj`).

| Repository secret | Value |
|---|---|
| `SPARKLE_PRIVATE_KEY` | Already used by the macOS release (`ci.yml`). The base64 private key exported by Sparkle's `generate_keys -x <file>`. |

No new secret is needed. The private key never enters the repository, and the workflow never passes it to pull-request runs (they sign with an ephemeral key).

Two checks run before anything is published:

- The key must be a 32-byte Ed25519 seed (44 base64 characters), the format Sparkle 2's `generate_keys` creates. A legacy Sparkle 1 key (96 bytes, 128 characters) is refused: it can only be read by Sparkle's own `sign_update`. If this happens, the signing step has to move to a macOS runner that uses `sign_update`. Do **not** generate a new key, because installed Macs only accept the current one.
- The public key derived from the secret must equal `SUPublicEDKey`. A wrong or rotated secret therefore fails the run instead of publishing updates that no installed app would accept.

## How to release

Releasing is the user's decision alone, as on macOS.

1. Make sure the commit is on `main`. The workflow refuses to publish any other commit, because `dev` never publishes.
2. Do one of the following:
   - Run **Actions → Windows Release → Run workflow**, enter the version and tick `publish`. Without `publish`, the run builds and signs with the real key and keeps the installers and appcast as workflow artifacts (14 days), but creates no release.
   - Push the tag: `git tag windows-v1.0.0 <commit> && git push origin windows-v1.0.0`. A pushed tag always publishes.
3. Windows versions grow independently of macOS versions. WinSparkle offers the highest compatible `sparkle:version`, so the workflow refuses a version that is not above the last `windows-v*` tag, and a manual run refuses a tag that already exists. A dry run (without `publish`) works from any branch.
