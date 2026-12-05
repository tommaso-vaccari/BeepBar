# Sync oracle

Differential checks of the shared Core between platforms (#256), run by `SyncOracleTests` in the
regular `swift test` on macOS, Linux and Windows.

- `scenarios/`: one file per behavior in [`docs/sync-behavior.en.md`](../../docs/sync-behavior.en.md).
  Each scenario lists what Moodle shows (`remote`, `refuse`), what the user does on disk (`local`) and
  the actions to run (`sync`, `resolveConflict`, `resolveRemoteChange`, `renameCourse`, `organizeModule`).
- `references/`: the result each scenario must produce after every action: sync counts or the error,
  the sync folder's tree and contents, baselines, conflicts, pending choices under To resolve, course
  and module folders, recovery journals and the Trash. macOS is the reference platform.
- `platform-differences.json`: the reviewed list of intended differences. Each entry names the
  scenario, the platforms, the alternative reference under `references/` and the reason. An entry
  whose alternative equals the shared reference fails, so it is removed once the platform catches up.

A Core change that alters any of these results on one platform only fails that platform's tests.

## Changing a reference

1. Change the behavior and `docs/sync-behavior.en.md` (and the Italian version) together.
2. Run `BEEPBAR_SYNC_ORACLE_RECORD=1 swift test --filter SyncOracleTests` on macOS. It rewrites the
   file each scenario compares against on that platform.
3. Review the diff of `references/` like code, then run the tests again without the variable.

A failing comparison prints the full actual result, so an alternative reference for Windows can be
taken from the Windows CI log.

## Adding a scenario

Add `scenarios/NN-name.json`, record it, check the reference against the behavior document, and
check that it fails when the behavior it covers is removed.
