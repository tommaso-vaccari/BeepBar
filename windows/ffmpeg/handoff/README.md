# #491 handoff files: REMOVE THIS FOLDER BEFORE MERGING THE PR

- `0001-*.patch`: shared segment/sample arithmetic (`BeepbarEngine/Recordings/LivePipeline.swift`, tests, and
  `LiveAudioSession.swift` calling it). Made on `dev` b6551f1; it belongs in a PR into `dev`, not `windows`.
  Reviewed by the coordinator. Never compiled: no Swift toolchain was available.
  Apply: `git switch -c <branch> origin/dev && git am <path to the patch saved outside the tree>`.
  Merge only with Windows Core and the macOS tests green.
- `backend-facts.md`: isolator candidates, licences, sizes, published CPU figures.
