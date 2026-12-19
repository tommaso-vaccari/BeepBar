# BeepBar design references

This branch holds the design references that are too large to keep in the code history. It has no shared history with `dev` or `main` and is never merged.

- `docs/new-ui/design/`: the full Claude Design export (macOS and Windows `.dc.html` boards, `_runtime/`, `assets/`), as of the 18 Dec 2026 export from #516.
- `docs/windows/parity/`: the Windows parity references rendered on macOS, with `manifest.json`.

`dev` keeps only what the app, the tests and `scripts/fidelity` read: `docs/new-ui/design/app.css`, `win.css`, `canvas.json`, `Prototipo.dc.html`, `boards/` and the boards that were already on `main`.

To use the references next to a checkout:

```bash
git fetch origin design
git worktree add ../beepbar-design origin/design
```

Update this branch with a new commit when the design is exported again.
