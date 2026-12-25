# macOS design reference

The mockup the macOS interface was built from. Tests and generators read [`design/`](design/); the app is the reference wherever the two differ.

| File | Contents |
|---|---|
| [`spec.md`](spec.md) | tokens, palette, typography, motion, states, menus, shortcuts, IT→EN glossary |
| [`spec/01-visual-system.md`](spec/01-visual-system.md), [`02-screens`](spec/02-screens.md), [`04-motion`](spec/04-motion.md), [`06-implementation-notes`](spec/06-implementation-notes.md) | companion specifications |
| [`spec/08-menu-bar-icon.md`](spec/08-menu-bar-icon.md) | menu bar icon, with its [reference implementation](spec/MenuBarIcon.swift.txt) (not compiled) |
| [`components.md`](components.md) | shared components |
| [`parity.md`](parity.md) | where each feature lives, and the owner decisions |
| [`fidelity.md`](fidelity.md) | reference renderer and app capture (`scripts/fidelity/`) |

`design/boards/` holds board images exported on 3 Dec 2026. A new export uses the names in `design/boards.json`, then `cwebp -q 92 -m 6`.
