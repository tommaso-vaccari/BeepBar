# Win32 tray proof

The C/Win32 tray proof creates an idle handle through the headless C ABI, shows its state on demand, and destroys it on quit. It stays idle throughout the experiment. The synthetic paths and token are placeholders. Real file sync depends on the Windows filesystem work in #255. The runner sample informs the language decision for the Windows shell.

On Windows x64, use the same Swift 6.2.1, clang and SQLite environment as the Windows Core job, then run:

```powershell
swift build --product BeepbarCore
python windows/tray-spike/run.py
```

The script builds in a temporary directory, runs the message loop for five seconds, checks the idle state, sends the same quit command used by the menu, and reports elapsed time, process CPU time and working set. `tray_added=0` records that the runner did not add the notification icon. For manual interaction, compile using the command in `run.py` and run the executable without `--self-test` with the Swift build directory on `PATH`. Click the icon to open the menu.

All handle calls occur serially on the window thread. The tray stays idle, so it registers no observer. Destroy requests cancellation and returns without waiting for active work. The process keeps the linked DLL loaded until exit. The full C API contract is in [docs/windows-c-api.md](../../docs/windows-c-api.md).
