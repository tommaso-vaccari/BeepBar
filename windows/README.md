# Windows development environment

One command prepares a Windows 11 machine for Core work, with the same toolchain as CI. The Windows Core workflow runs the same `scripts/windows/env.ps1` as your terminal, so local and CI setup cannot drift.

| Script | Does |
|---|---|
| [`scripts/windows/check.ps1`](../scripts/windows/check.ps1) | Read-only. Prints one row per component with its status and the fix. |
| [`scripts/windows/bootstrap.ps1`](../scripts/windows/bootstrap.ps1) | Installs what `check.ps1` reports as missing. Dry run unless `-Apply`. |
| [`scripts/windows/env.ps1`](../scripts/windows/env.ps1) | Configures the current session: MSVC developer shell, SQLite from vcpkg, a working Python. Changes nothing persistent. |

## Requirements

| Component | Version | Why |
|---|---|---|
| Windows 11 | 22H2 or later (build 22621+), x64 or arm64 | Minimum for the Windows app (D9 in [#440](https://github.com/tommaso-vaccari/BeepBar/issues/440)). |
| Git | Git for Windows | Source control. Its Git Bash runs the repository's `.sh` scripts. |
| Python 3 | 3.9 or later | Runs the smoke scripts. The `py` launcher is fine. |
| Visual Studio Build Tools | 2022 (17.x) with `VC.Tools.x86.x64`, `VC.Tools.ARM64` | MSVC toolchain for Swift. See the note below. |
| Windows SDK | 10.0.22621 or later | Windows headers. Installed with Visual Studio (`Windows11SDK.22621`). |
| VC++ Redistributable | 14.28 or later, for your architecture (x64 or arm64) | Swift toolchain runtime. Installed separately because Swift is installed without dependencies. |
| Swift | 6.2.1 exactly | Pinned in CI. Any other version is a mismatch. |
| vcpkg | Classic-mode clone | Provides `sqlite3:x64-windows` / `sqlite3:arm64-windows`. Default root `%LOCALAPPDATA%\vcpkg`, or `VCPKG_ROOT`. |
| .NET SDK | 10.0.x | Windows app (ADR-8). |
| WiX | 5.0.2, dotnet global tool | MSI installer (ADR-6). |
| WebView2 Runtime | Evergreen | Sign-in. |
| Windows App SDK | 2.x | Comes from NuGet (self-contained app, pinned by #468). Nothing to install. |
| Developer Mode | On | SwiftPM creates symlinks, which need it (per swift.org). |

**Why VS 2022 on x64.** Swift 6.2.1's Clang 19 predates the STL of VS 2026, so x64 builds must use VS 2022. No arm64 CI image has VS 2022. Arm64 accepts any Visual Studio with the ARM64 tools and lifts the STL version gate with `_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH` (see the arm64 test command below).

Core work (`swift test`) needs only Git, Python, Visual Studio, the Windows SDK, Swift and vcpkg. The rest is for the Windows app.

## Quick start

Use PowerShell 7.4 or later (`pwsh`) from the repository root. The scripts refuse older versions, including Windows PowerShell 5.1.

0. Install PowerShell 7.4 or later if missing (the scripts refuse older versions), then use `pwsh`:

   ```powershell
   winget install --id Microsoft.PowerShell -e --source winget
   ```

1. See the plan. Nothing changes:

   ```powershell
   ./scripts/windows/bootstrap.ps1
   ```

2. Install what is missing:

   ```powershell
   ./scripts/windows/bootstrap.ps1 -Apply
   ```

   Visual Studio, Swift, .NET, the VC++ Redistributable and WebView2 ask for administrator rights (UAC). Approve the prompts. Then open a new terminal so the installers' `PATH` changes apply.

3. In the new `pwsh`, configure the session and run the smoke test:

   ```powershell
   ./scripts/windows/env.ps1; ./scripts/windows/check.ps1 -Smoke
   ```

Manual steps (Git, Python, Developer Mode, an existing Visual Studio without the right components) are printed with their fix. Do them, then run `bootstrap.ps1` again.

## What bootstrap never does

- It never upgrades, downgrades or replaces an installed component of another version. It reports `MISMATCH` and you decide.
- It never modifies an existing Visual Studio. It prints the `vs_installer modify` command to run.
- It never changes persistent environment variables or registry settings itself. Installers may update `PATH`.
- It never installs Python or Git.
- It installs Swift with `--skip-dependencies`. Otherwise the winget manifest would also install Python 3.9, which is out of support.

`-Only <names>` limits a run to some components, for example `-Only vcpkg,WiX`. Use the names `check.ps1` prints. `-Arch x64|arm64` overrides the detected architecture.

## Daily commands

Run `./scripts/windows/env.ps1` once per session first.

| Task | Command |
|---|---|
| Targeted Core tests | `swift test --filter <Suite>` |
| Full suite before a push (x64) | `./scripts/windows/test.ps1` |
| Full suite (arm64) | `./scripts/windows/test.ps1 -Xcxx -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH -Xcc -D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH` |
| Core DLL | `swift build --product BeepbarCore` |
| C ABI smoke test | `python windows/headless-smoke/run.py` |
| Tray lifecycle proof | `python windows/tray-spike/run.py` |
| Toolchain check | `./scripts/windows/check.ps1` (`-Scope Core` checks only what CI checks, `-Json` for machine output) |
| Smoke test | `./scripts/windows/check.ps1 -Smoke` |

`-Smoke` runs `env.ps1`, then `swift test --filter AppLanguageTests`, and fails unless at least 9 tests ran. The count matters because a filter that matches nothing still exits 0. Without the app toolchain, use `-Scope Core -Smoke`.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `python` opens the Microsoft Store | That is the Store alias. Use `py`, or run `env.ps1`: it puts the real Python first on `PATH` for the session. |
| `bash` in PowerShell starts WSL | `C:\Windows\System32\bash.exe` is the WSL launcher. The scripts use Git Bash, `<Git>\bin\bash.exe`. |
| `This session is already configured for x64` | `env.ps1` runs once per session and architecture. Open a new `pwsh` for the other architecture. |
| vcpkg cannot install `sqlite3` | The vcpkg bundled with Visual Studio (a `VCPKG_ROOT` ending in `\VC\vcpkg`) cannot do classic-mode installs, so the scripts ignore it and fall back to `%LOCALAPPDATA%\vcpkg`. To use another clone, pass `-VcpkgRoot <path>` to `env.ps1`. |
| A `.sh` script fails in Docker or Linux with `set: pipefail: invalid option name` | With `core.autocrlf=true`, shell scripts are checked out with CRLF line endings. Git Bash tolerates them, Linux does not. Convert the file to LF, or use a checkout with `core.autocrlf=false`. |

## CI

[`.github/workflows/windows-core.yml`](../.github/workflows/windows-core.yml) runs `env.ps1` and `check.ps1 -Scope Core` before the tests, on `windows-2022` (x64) and `windows-11-arm` (arm64). A toolchain that fails `check.ps1 -Scope Core` locally would fail there too.

## References

- [AGENTS.md](../AGENTS.md): workflow, verification and test rules.
- [#440](https://github.com/tommaso-vaccari/BeepBar/issues/440): Windows decisions.
- [Core C API](../docs/windows-c-api.md).
- [Windows releases](release/README.md).
