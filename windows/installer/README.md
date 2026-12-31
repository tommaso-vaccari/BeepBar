# Windows installer (#474)

A per-user WiX MSI: installs to `%LOCALAPPDATA%\Programs\BeepBar` without elevation, not code-signed. Upgrades replace the program only; user data (`%LOCALAPPDATA%\BeepBar`) and the course folder are never part of the package.

```powershell
./scripts/build-ffmpeg.ps1 -Arch x64 -Output out/ffmpeg   # or an artifact of windows-ffmpeg.yml; needs MSYS2
./scripts/windows/build-msi.ps1 -Arch x64 -Version 4.1.0,4.0.99 -FFmpeg out/ffmpeg -OutputDir out   # the second MSI is for the upgrade test
./scripts/windows/smoke-msi.ps1 -Msi out/BeepBar-4.1.0-windows-x64.msi -LowerMsi out/BeepBar-4.0.99-windows-x64.msi -Payload out/app
```

The smoke test installs, launches, upgrades and uninstalls for real. Run it on a disposable machine or CI runner only.

- Only the Italian and English language folders of the Windows App SDK are packaged.
- The MSI does not start BeepBar after installing.
- A running BeepBar is closed by the Restart Manager.
- Uninstall removes the program, the Start menu shortcut and the "open at login" item. It deletes the saved sign-ins (`%LOCALAPPDATA%\BeepBar\credential.dpapi`, `recordings-session.dpapi` and their temporaries); an upgrade keeps them. If another program holds one of the `.dpapi` files open, Windows deletes it once at the next logon (`RunOnce`), and an install removes that pending deletion. Settings, the sync database and the logs stay.
- `.github/workflows/windows-installer.yml` produces CI artifacts only. It never creates a tag or a release.

## Updates (#475)

WinSparkle checks the appcast of the [latest release](../release/README.md#feeds-976) every 8 hours, downloads the MSI and verifies its EdDSA signature. When the user chooses to install, BeepBar quits as from its menu (a running sync is cancelled, with up to 5 s to stop, as on the Mac) and `BeepBarUpdate.exe` (copied next to the download) runs `msiexec /passive` and starts BeepBar again, also when the installation failed. Development and test builds do not check.

With "Install updates automatically" on (Settings, Advanced, off by default, #865) the app reads the feed itself before an automatic check. Only when it offers a newer version and BeepBar is idle (no window or tray panel, no lecture playing or paused, no sync, no command of an agent under way) does it call `win_sparkle_check_update_with_ui_and_install`: WinSparkle shows its progress window, downloads and verifies as above, and the update installs without a question. A version is tried once. If it is still offered later, or BeepBar has not been idle for three days (also counted across restarts), WinSparkle asks as usual. A check asked for while such a download is under way never makes it install without asking.

If the engine refuses to start, BeepBar shows the error and then looks for an update with a window, also with automatic installation off; with the automatic check off the error asks first. It ends when that window is closed or has handed over the installer, or after a minute when no new version was found.
