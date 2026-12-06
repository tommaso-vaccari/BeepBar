# Motion study — control continuity

Researched before implementation, 6 December 2026. Scope: selection indicators, control hover/press feedback and toggles. Existing page/surface animations are recorded below to keep a common rhythm; their implementation belongs to the concurrent page/overlay/panel work. No Watchlist or materials-row interaction edits.

## References and interpretation

- [Apple HIG: Motion](https://developer.apple.com/design/human-interface-guidelines/motion): purposeful, consistent feedback, continuity and accessibility; movement should clarify the relationship between states.
- [WWDC23: Animate with springs](https://developer.apple.com/videos/play/wwdc2023/10158/): springs preserve velocity when retargeted. Duration is perceptual, not a hard completion deadline; bounce controls overshoot. Zero bounce is a useful default, around 0.15 is subtle, around 0.3 visibly playful. Response/damping parameters are used here for the quieter selection spring.
- [WWDC23: Explore SwiftUI animation](https://developer.apple.com/videos/play/wwdc2023/10156/): `.smooth` has no bounce, `.snappy` a little, `.bouncy` more. A duration is not interchangeable with response or exact settling time. Avoid using the same lively preset for every interaction.
- Local authority: `spec/04-motion.md` and `design/source/app.css` under `/Users/tommasozanatta/Downloads/docs/new-ui/`. Explicit prototype timings win over general guidance. CSS curves are translated to physical springs for moving indicators so repeated clicks preserve continuity instead of restarting a cubic timing curve.
- Finder/Notes sidebar selection, System Settings switches/appearance choices and Music navigation are visual references for restrained, direct feedback. These are qualitative references from platform familiarity, **not measured recordings or claims about Apple's private implementation**. The requested gliding sidebar is a deliberate design choice. No invented measured native durations.

## Decisions by element

| Element | Reference / intended sensation | Curve / timing | Reason |
| --- | --- | --- | --- |
| Segmented pickers: appearance, materials, lesson filters, News, onboarding, panel preferences | System Settings + spring session; prototype `.seg.sl` | Physical spring, response 0.34 s, damping 0.84, blend 0; label follows the same transaction | One shared, content-sized pill moves between destinations. Only a hint of overshoot; preserve the spring's current position/velocity when interrupted. No delayed selection writes. |
| Settings tabs, sidebar fixed/course rows | Finder/Notes hierarchy, HIG continuity | Same selection spring | One indicator per group, stable namespace across selections; keep label weight/colour synchronized. Hover is a separate layer so it cannot dissolve the moving selection. |
| List/grid picker | Music view choices; prototype `.vtg` | Same selection spring | A single existing offset indicator retargets continuously; no per-button fill swaps. |
| Hover washes on controls/rows/cards | Finder's restrained pointer feedback; HIG feedback | Enter 0.15 s prototype `ease` (.2,.8,.2,1); leave 0.25 s ease-in-out | Immediate recognition with a soft trailing fade, no flicker when traversing adjacent rows. Preserve existing colours and hit areas. |
| Buttons, icon buttons, options | Native macOS direct manipulation; prototype active/release | Down 0.08 s ease-out; return physical spring 0.32 s, bounce 0.18 | Keep existing subtle scale amplitudes. Fast contact, gently settling release; never scale from zero. |
| Switches | System Settings switches; prototype `.tg` | Thumb response 0.32 s, damping 0.84; track 0.25 s `ease`; stretch 0.18 s `ease` | Distinct travel, fill and press channels. Interruptible spring follows rapid reversals without a timer or sequence that can go stale. |
| Radio/choice selection | System Settings; prototype `.radio` | 0.26 s physical spring, bounce 0.18 | Settle the existing ring thickness/colour; preserve the selected appearance. |
| Page replacement / folder expansion | HIG spatial continuity; prototype | Existing enter 0.30–0.34 s `ease`, 6 pt rise; cover 0.45 s | Orient without slowing navigation. No new page effects in this control pass. |
| Sheets / menus / alerts | HIG hierarchy; prototype | Existing sheet 0.34 s `ease`, exit 0.18 s ease-in; menu 0.18 s; alert 0.32 s spring | Small starting transforms (0.92–0.98), quicker exits. Owned by overlay work. |
| Toast / selection bar / confirmation | HIG action feedback; prototype | Existing 0.38/0.40 s spring, toast exit 0.20 s ease-in | Slightly more expressive than navigation; finite and quiet at rest. Owned by overlay work. |

## Implementation constraints and verification

Use `BeepbarStyle.Motion` as the curve authority and `.motionAnimation` as the accessibility boundary. Reduce Motion removes sliding/scaling (instant state changes allowed by the spec). Shared indicator geometry must have identity transitions so old/new copies do not crossfade. Namespace ownership remains above individual rows. Each state change retargets immediately, with no sleep, deferred task or animation lockout.

Preserve all control metrics, colours, fonts and layout. Build with `swift build --product Beepbar`; inspect only the isolated `BeepbarGlass` harness and capture only its window. Static captures verify appearance, not spring velocity or exact perceptual timing; report that limit candidly.

## Verification result

- `swift build --product Beepbar --disable-sandbox` passed with temporary module caches. Existing actor/sendability warnings remain outside this change. Sparkle 2.10.1 was copied into this worktree's ignored build cache from the already-resolved local cache because terminal DNS cannot reach GitHub; package versions and the manifest were unchanged.
- `git diff --check` passed. No tests were written or run, following the common brief.
- Prepared and signed only the prescribed `BeepbarGlass` executable. Attempted Settings with `--ui-preview --shell-preview --page=settings --language=it`. The sandbox reported Launch Services / `com.apple.hiservices-xpcservice` connection failures and never printed a window number; the harness was then stopped. Computer Use could not resolve the standalone executable as an app. No screenshots were taken, and no normal/Release app was launched.
- Consequently live visual inspection, rapid-click spring retargeting, dynamic Reduce Motion and cross-appearance continuity are unverified at runtime. The implementation uses immediate binding writes, persistent namespaces, physical springs and the existing accessibility animation gate; these properties were checked in source and compiled, not observed in a working GUI session.
- Watchlist files, the materials row overlay, AppKit callbacks, changelog and Git history are untouched.
