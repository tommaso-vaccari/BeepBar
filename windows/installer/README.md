# Windows installer (#474)

A per-user WiX MSI: installs to `%LOCALAPPDATA%\Programs\BeepBar` without elevation, not code-signed. Upgrades replace the program only; user data (`%LOCALAPPDATA%\BeepBar`) and the course folder are never part of the package.

```powershell
./scripts/windows/build-msi.ps1 -Arch x64 -Version 4.1.0,4.0.99 -OutputDir out   # the second MSI is for the upgrade test
./scripts/windows/smoke-msi.ps1 -Msi out/BeepBar-4.1.0-windows-x64.msi -LowerMsi out/BeepBar-4.0.99-windows-x64.msi -Payload out/app
```

The smoke test installs, launches, upgrades and uninstalls for real. Run it on a disposable machine or CI runner only.

- Only the Italian and English language folders of the Windows App SDK are packaged.
- The MSI does not start BeepBar after installing. Restarting after an update is part of #475.
- A running BeepBar is closed by the Restart Manager.
- Uninstall removes the program, the Start menu shortcut and the "open at login" item. Settings, the sync database and the saved sign-in stay.
- `.github/workflows/windows-installer.yml` produces CI artifacts only. It never creates a tag or a release.
