# Windows releases

`.github/workflows/windows-release.yml` builds, signs and publishes BeepBar for Windows. Until the Windows shell exists (#258), a release contains the Core only: `BeepbarCore.dll` with its C API (`docs/windows-c-api.md`). The pipeline is ready for the shell: once it ships an installer, the installer replaces the zip as the update enclosure (see "When the shell arrives").

## Principles

- **Not code-signed.** No Authenticode certificate, now or later. Update integrity comes from the EdDSA signature that WinSparkle checks, the same scheme Sparkle uses on macOS.
- **GitHub Releases only.** No winget, Scoop or store packages.
- **Updates without friction.** WinSparkle (0.9.0 or later, EdDSA support) reads the signed appcast and installs in place, as Sparkle does on macOS.

## What a release contains

The release is tagged `windows-v<MAJOR.MINOR.PATCH>` and includes:

| Asset | Content |
|---|---|
| `BeepbarCore-<version>-windows-x64.zip` | `bin/` (`BeepbarCore.dll` and every DLL it needs: Swift runtime, Foundation, ICU, SQLite, MSVC runtime), `lib/BeepbarCore.lib`, `include/BeepbarHeadless.h`, `docs/windows-c-api.md`, `LICENSE`, `THIRD_PARTY_NOTICES.txt` |
| `BeepbarCore-<version>-windows-arm64.zip` | The same for ARM64 |
| `appcast-windows.xml` | WinSparkle feed: one item per architecture (`sparkle:os="windows-x64"` / `"windows-arm64"`), each with `sparkle:edSignature` and `length` |

`scripts/windows_release.py package` finds the runtime DLLs by reading the PE import tables recursively. It fails the build if a DLL is neither bundled nor part of Windows, or if its architecture is wrong. The build job then runs a C consumer from the unpacked `bin/` with only `System32` on `PATH`, so a bundle that would not load on a clean machine fails in CI.

Windows releases are always created as **pre-releases and never "latest"**. The macOS feed is `releases/latest/download/appcast.xml`, so a Windows release marked latest would cut every Mac off from updates. The publish job checks this after creating the release. The `windows-v` prefix also keeps these tags out of the `v*` lookup that numbers macOS releases.

## Signing key (secret to set)

The Windows feed is signed with the **same EdDSA key as macOS**. The public key is `SUPublicEDKey` in `App/Info.plist`, and the Windows shell will embed it (WinSparkle: `win_sparkle_set_eddsa_public_key` or the `EdDSAPub` resource).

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
   - Run **Actions → Windows Release → Run workflow**, enter the version and tick `publish`. Without `publish`, the run builds and signs with the real key and keeps the zips and appcast as workflow artifacts (14 days), but creates no release.
   - Push the tag: `git tag windows-v1.0.0 <commit> && git push origin windows-v1.0.0`. A pushed tag always publishes.
3. Windows versions grow independently of macOS versions. WinSparkle offers the highest compatible `sparkle:version`, so the workflow refuses a version that is not above the last `windows-v*` tag, and a manual run refuses a tag that already exists. A dry run (without `publish`) works from any branch.

## When the shell arrives (#258)

- The build job adds the shell and an installer (Inno Setup, MSI or NSIS) to each architecture. The installer becomes the `--archive` passed to `appcast`, with `--installer-arguments` for an unattended update (for example `/SILENT /SP-` for Inno Setup or `/passive` for MSI; WinSparkle shows no UI during the install).
- The shell embeds `SUPublicEDKey` and points WinSparkle at a stable feed URL. Today each release carries its own `appcast-windows.xml` at `releases/download/windows-v<version>/appcast-windows.xml`. The `releases/latest/download/…` URL used on macOS is not available, because Windows releases are never "latest". The stable URL has to be decided together with the shell. One option is a fixed `windows-feed` release whose `appcast-windows.xml` asset each publication replaces.
- `docs/windows-c-api.md` says ARM64 must recheck the calling-convention rule before shipping. Windows on ARM64 also has a single C calling convention, so the rule holds. The arm64 smoke test in this workflow calls the API through it.
