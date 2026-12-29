#!/usr/bin/env python3
"""Generates the WinUI 3 theme resources from the Windows design reference.

Source of truth: docs/new-ui/design/win.css (the Windows 11 layer, `.w11` scope: the generated `PAL` block
holds the colours of every palette, light and dark; the layer before it holds radii, type, motion) and
PALETTES below (their names and order). WinPrototipo.dc.html, which lives on the design branch, is compared
with both when it is there or given with --proto. Re-run whenever the design is revised; never edit the generated files by hand:

    python3 scripts/windows/gen-tokens.py            # write windows/app/BeepBar.App/Theme/*.xaml
    python3 scripts/windows/gen-tokens.py --check    # exit 1 if the committed output is stale (CI)

Output (windows/app/BeepBar.App/Theme/)
---------------------------------------
Tokens.xaml            Everything that does not depend on the palette: fonts, type ramp (+ TextBlock styles),
                       radii, stroke, spacing, motion, focus colour. Merge once, in App.xaml.
Palette.<Name>.xaml    One file per palette (Politecnico = default, Classica, Carta, Nebbia, Nitido, Aurora), with
                       identical keys, each with ThemeDictionaries `Light` and `Dark`. The app merges exactly one of
                       them and swaps it to change palette (the user "Personalizzata" palette is computed at run
                       time from the same keys and is not generated). Why not one file with every palette: WinUI
                       parses every merged dictionary at load, so six palettes would cost six times the startup
                       work (budget B1); a file per palette costs one.
HighContrast.xaml      The same keys for a Windows contrast theme (#850), one file for every palette, the user's too: only
                       a `HighContrast` theme dictionary, made of system colours. Merged after the palette: WinUI searches
                       the last dictionary first, and a palette, which has no such dictionary, answers with its Light one.

Keys (all start with `Bb`, PascalCase; `<T>` below is the token name)
------------------------------------------------------------------
Bb<T>Color / Bb<T>Brush   palette colours, one Color and one SolidColorBrush each (alpha kept, `#AARRGGBB`).
                          Tokens: Label Secondary Tertiary Hairline Fill Fill2 Selection SelectionStrong
                          Accent AccentHover AccentPressed OnAccent  New NewInk NewBackground
                          Ok OkInk OkBackground  Warn WarnInk WarnBackground  Bad BadInk BadBackground
                          Mica Layer LayerSolid Surface Surface2 Field  Control ControlHover ControlPressed
                          ControlBorder ControlBorderBottom  RowHover RowSelected  Acrylic AcrylicBorder
                          Scrim MicaTintA MicaTintB Tint1 Tint2 Tint3  Course01 ... Course10
BbFocusColor / BbFocusBrush      Tokens.xaml, Light/Dark (not palette dependent).
BbContentBrush                   Tokens.xaml, Light/Dark: the gradient of the page's ground (`.main`).
BbRimLightColor, BbRimDarkColor  the light along the top edge of a card (`--hl`).
BbPaneDarkBrush                  what a pane is in the dark theme, in every palette (`.w11.dark .pane`).
BbBadgeInkDarkBrush, BbWarnBadgeInkBrush   the words on a blue badge in the dark theme, on an amber one in both.
BbFontText, BbFontDisplay        FontFamily (Segoe UI Variable Text / Display, then Segoe UI).
BbFontWeightRegular|Medium|SemiBold|Bold
BbType<Step>Size|LineHeight|Weight (x:Double, x:Double, FontWeight) and Bb<Step>TextStyle (TextBlock style).
                          Steps: Caption CaptionStrong Body BodyStrong ... Display (see RAMP below).
BbRadiusControl (4), BbRadiusOverlay (8)   CornerRadius.      BbStrokeThin (1)   Thickness.
BbSpace<N>                x:Double, N = the px values the CSS uses at least 10 times in gap/padding/margin.
BbMotion<Name>Ms          x:Double milliseconds (Duration is not a primitive in XAML resources): Fast150, ...
BbEase<Name>              x:String KeySpline "x1,y1,x2,y2": Out, In, Spring, SpringSoft, Fade.
BbMotionSlideMs/BbMotionRollMs and BbEaseSlide/BbEaseRoll   the `--slide` and `--roll` gestures.

WinUI overrides (inside the palette ThemeDictionaries)
------------------------------------------------------
So native controls pick up the palette without per-control styles, the palette files also redefine the
Fluent keys below (value = the Bb token). The system accent is mapped to the palette's graphite accent;
blue exists only as `BbNew*` ("Nuovo"):
  SystemAccentColor, SystemAccentColorDark1..3, SystemAccentColorLight1..3     (the CSS `--acc-*` ramp; in dark Light2=Light3=Accent)
  AccentFillColorDefaultBrush=Accent, AccentFillColorSecondaryBrush=AccentHover, AccentFillColorTertiaryBrush=
  AccentPressed, TextOnAccentFillColorPrimaryBrush=OnAccent
  TextFillColorPrimaryBrush=Label, ...SecondaryBrush=Secondary, ...TertiaryBrush=Tertiary
  ControlFillColorDefaultBrush=Control, ...SecondaryBrush=ControlHover, ...TertiaryBrush=ControlPressed
  ControlStrokeColorDefaultBrush=ControlBorder, DividerStrokeColorDefaultBrush=Hairline
  SubtleFillColorSecondaryBrush=Fill, SubtleFillColorTertiaryBrush=Fill2
  LayerFillColorDefaultBrush=Layer, CardBackgroundFillColorDefaultBrush=Surface, SolidBackgroundFillColorBaseBrush=Mica, ContentDialogTopOverlay=LayerSolid, ContentDialogBackground=Mica
  AccentButtonBackground, ListViewItemBackgroundSelected (and ...PointerOver, ...Pressed), MenuFlyoutItemBackgroundPointerOver =
  gradients of Accent (`.btn.prim`, `.row.sel`, `.mi:hover`); Look.Make writes the same ones for a palette of the user's
  SystemFillColorSuccessBrush=Ok, ...CautionBrush=Warn, ...CriticalBrush=Bad (+ ...BackgroundBrush = *Background)

Not generated: shadows and the desktop wall (mockup-only), Mica tint gradients (the app uses real Mica; the
`Mica*` colours are the fallback), taskbar colour, letter-spacing of the display
sizes (CSS -0.1..-0.4 px).
"""
import argparse, pathlib, re, sys

HEADER = "generated by scripts/windows/gen-tokens.py from win.css — do not edit"
XMLNS = 'xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"'

# CSS custom property -> token name. Order is the order in the generated files.
COLORS = [("label", "Label"), ("sec", "Secondary"), ("ter", "Tertiary"), ("hair", "Hairline"), ("fill", "Fill"), ("fill-2", "Fill2"),
          ("sel", "Selection"), ("sel-strong", "SelectionStrong"),
          ("accent", "Accent"), ("accent-h", "AccentHover"), ("accent-p", "AccentPressed"), ("on-accent", "OnAccent"),
          ("new", "New"), ("new-ink", "NewInk"), ("new-bg", "NewBackground"),
          ("ok", "Ok"), ("ok-ink", "OkInk"), ("ok-bg", "OkBackground"),
          ("warn", "Warn"), ("warn-ink", "WarnInk"), ("warn-bg", "WarnBackground"),
          ("bad", "Bad"), ("bad-ink", "BadInk"), ("bad-bg", "BadBackground"),
          ("mica", "Mica"), ("layer", "Layer"), ("layer-solid", "LayerSolid"), ("surface", "Surface"), ("surface-2", "Surface2"), ("field", "Field"),
          ("ctl", "Control"), ("ctl-h", "ControlHover"), ("ctl-p", "ControlPressed"), ("ctl-b", "ControlBorder"), ("ctl-bb", "ControlBorderBottom"),
          ("row-h", "RowHover"), ("row-s", "RowSelected"), ("acr", "Acrylic"), ("acr-b", "AcrylicBorder"), ("scrim", "Scrim"),
          ("mica-a", "MicaTintA"), ("mica-b", "MicaTintB"), ("tint-1", "Tint1"), ("tint-2", "Tint2"), ("tint-3", "Tint3")]
COLORS += [("k%d" % i, "Course%02d" % i) for i in range(1, 11)]
# Present in the CSS but deliberately not generated (see the docstring).
SKIPPED = {"win", "tbk", "wall"}
# Palette id in win.css -> name, in the order of the picker.
PALETTES = {"polimi": "Politecnico", "classica": "Classica", "carta": "Carta", "nebbia": "Nebbia", "nitido": "Nitido", "aurora": "Aurora"}
ACCENT_RAMP = [("acc-s", "SystemAccentColor"), ("acc-d1", "SystemAccentColorDark1"), ("acc-d2", "SystemAccentColorDark2"), ("acc-d3", "SystemAccentColorDark3"),
               ("acc-l1", "SystemAccentColorLight1"), ("acc-l2", "SystemAccentColorLight2"), ("acc-l3", "SystemAccentColorLight3")]
OVERRIDES = [("AccentFillColorDefaultBrush", "Accent"), ("AccentFillColorSecondaryBrush", "AccentHover"), ("AccentFillColorTertiaryBrush", "AccentPressed"),
             ("TextOnAccentFillColorPrimaryBrush", "OnAccent"),
             ("TextFillColorPrimaryBrush", "Label"), ("TextFillColorSecondaryBrush", "Secondary"), ("TextFillColorTertiaryBrush", "Tertiary"),
             ("ControlFillColorDefaultBrush", "Control"), ("ControlFillColorSecondaryBrush", "ControlHover"), ("ControlFillColorTertiaryBrush", "ControlPressed"),
             ("ControlStrokeColorDefaultBrush", "ControlBorder"), ("DividerStrokeColorDefaultBrush", "Hairline"),
             ("SubtleFillColorSecondaryBrush", "Fill"), ("SubtleFillColorTertiaryBrush", "Fill2"),
             ("LayerFillColorDefaultBrush", "Layer"), ("CardBackgroundFillColorDefaultBrush", "Surface"), ("SolidBackgroundFillColorBaseBrush", "Mica"), ("ContentDialogTopOverlay", "LayerSolid"), ("ContentDialogBackground", "Mica"),
             ("SystemFillColorSuccessBrush", "Ok"), ("SystemFillColorCautionBrush", "Warn"), ("SystemFillColorCriticalBrush", "Bad"),
             ("SystemFillColorSuccessBackgroundBrush", "OkBackground"), ("SystemFillColorCautionBackgroundBrush", "WarnBackground"),
             ("SystemFillColorCriticalBackgroundBrush", "BadBackground")]
# In a contrast theme (#850): system colour -> tokens. Text and what is behind it must be the two colours of one system pair
# (Window/WindowText, Highlight/HighlightText, ButtonFace/ButtonText): Windows promises no contrast between any others. Every ink
# but OnAccent can be on a row, a selection, a control or a tinted card, so all of those are Window; they show their state with an edge.
CONTRAST = {
    "Window": "Fill Fill2 Selection SelectionStrong NewBackground OkBackground WarnBackground BadBackground Mica Layer LayerSolid Surface Surface2 Field "
              "Control ControlHover ControlPressed RowHover RowSelected Acrylic Scrim MicaTintA MicaTintB Tint1 Tint2 Tint3",
    "WindowText": "Label Secondary Tertiary Hairline New NewInk Ok OkInk Warn WarnInk Bad BadInk ControlBorder ControlBorderBottom AcrylicBorder "
                  + " ".join("Course%02d" % i for i in range(1, 11)),
    "Highlight": "Accent AccentHover AccentPressed", "HighlightText": "OnAccent"}
# The Fluent keys get the values that WinUI's own HighContrast dictionary gives them: here they only undo the palette's.
CONTRAST_OVERRIDES = {
    "Window": "AccentFillColorDefaultBrush AccentFillColorSecondaryBrush AccentFillColorTertiaryBrush LayerFillColorDefaultBrush CardBackgroundFillColorDefaultBrush "
              "SolidBackgroundFillColorBaseBrush SystemFillColorSuccessBackgroundBrush SystemFillColorCautionBackgroundBrush SystemFillColorCriticalBackgroundBrush "
              "ContentDialogTopOverlay ContentDialogBackground",
    "WindowText": "TextOnAccentFillColorPrimaryBrush TextFillColorPrimaryBrush TextFillColorSecondaryBrush TextFillColorTertiaryBrush DividerStrokeColorDefaultBrush "
                  "SystemFillColorSuccessBrush SystemFillColorCautionBrush SystemFillColorCriticalBrush",
    "ButtonFace": "ControlFillColorDefaultBrush ControlFillColorSecondaryBrush ControlFillColorTertiaryBrush SubtleFillColorSecondaryBrush SubtleFillColorTertiaryBrush",
    "ButtonText": "ControlStrokeColorDefaultBrush"}
# States of WinUI's own controls whose content BeepBar draws with its inks. Under the pointer or selected, WinUI puts Highlight behind
# them, and WindowText on Highlight is no pair: here the ground stays Window and the state is an edge or the mark beside the row.
CONTRAST_STATES = {
    "Window": ["%s%s" % (key, state) for key in ("ListViewItemBackground", "NavigationViewItemBackground") for state in ("PointerOver", "Pressed", "Selected", "SelectedPointerOver", "SelectedPressed")]
              + ["ToggleButtonBackground" + state for state in ("PointerOver", "Pressed", "Checked", "CheckedPointerOver", "CheckedPressed")],
    "WindowText": ["%s%s" % (key, state) for key in ("ListViewItemForeground", "NavigationViewItemForeground") for state in ("PointerOver", "Pressed", "Selected", "SelectedPointerOver", "SelectedPressed")]
                  + ["ToggleButtonForeground" + state for state in ("PointerOver", "Pressed", "Checked", "CheckedPointerOver", "CheckedPressed")],
    # WinUI's own menus and accent buttons, which the palettes give a gradient: their text turns to HighlightText with them.
    "Highlight": ["AccentButtonBackground", "MenuFlyoutItemBackgroundPointerOver"]
                 + ["ListViewItemSelectionIndicator%sBrush" % state for state in ("", "PointerOver", "Pressed")]
                 + ["NavigationViewItemBorderBrush" + state for state in ("PointerOver", "Pressed", "SelectedPointerOver", "SelectedPressed")]
                 + ["ToggleButtonBorderBrush" + state for state in ("PointerOver", "Pressed", "Checked", "CheckedPointerOver", "CheckedPressed")]}
WEIGHTS = {400: "Regular", 500: "Medium", 600: "SemiBold", 700: "Bold"}
XAML_WEIGHT = {"Regular": "Normal", "Medium": "Medium", "SemiBold": "SemiBold", "Bold": "Bold"}
# type step names by (size, line height) for the `font:` shorthands of the CSS; unknown pairs get `Size<N>`.
RAMP_NAMES = {(12, 16): "Caption", (14, 20): "Body", (15, 20): "BodyStrongLarge", (16, 22): "Heading", (20, 28): "Subtitle",
              (22, 30): "DialogTitle", (28, 34): "PageTitle", (28, 36): "Title", (32, 40): "HeroTitle", (34, 42): "Display"}
SPACE_MIN_USES = 10
DURATION_MIN_USES = 2
FONT_WEB_ONLY = {"open sans", "system-ui", "sans-serif"}

# ------------------------------------------------------------------ CSS parsing

def split_decls(body):
    """`--a:1;--b:rgba(0,0,0,.5)` -> {a: "1", b: "rgba(0,0,0,.5)"} (custom properties only; `;` inside () is kept)."""
    body = re.sub(r"/\*.*?\*/", "", body, flags=re.S)
    out, depth, cur = [], 0, ""
    for ch in body:
        if ch == "(": depth += 1
        if ch == ")": depth -= 1
        if ch == ";" and depth == 0:
            out.append(cur); cur = ""
        else:
            cur += ch
    out.append(cur)
    res = {}
    for d in out:
        d = d.strip()
        if d.startswith("--"):
            k, _, v = d.partition(":")
            res[k[2:].strip()] = v.strip()
    return res

def parse_palettes(css):
    """The generated PAL block -> {palette id: {"light": {var: value}, "dark": {...}}}."""
    m = re.search(r"/\*PAL:BEGIN.*?\*/(.*?)/\*PAL:END\*/", css, re.S)
    if not m: raise SystemExit("win.css: PAL block not found")
    pals = {}
    for sel, body in re.findall(r"(?m)^([^{}\n]+)\{(.*?)\}$", m.group(1)):
        pid = re.search(r"\.pal-([a-z]+)", sel)
        pid = pid.group(1) if pid else None
        for s in sel.split(","):
            s = s.strip()
            mm = re.match(r"^\.(?:w11|pal-([a-z]+))(\.dark)?$", s)
            if not mm: raise SystemExit("win.css: unexpected PAL selector " + s)
            name = mm.group(1) or "polimi"
            pals.setdefault(name, {}).setdefault("dark" if mm.group(2) else "light", {}).update(split_decls(body))
    return pals

def parse_w11(css, dark=False):
    """Cascade of every plain `.w11{...}` (or `.w11.dark{...}`) rule, later declarations winning."""
    sel = r"\.w11\.dark" if dark else r"\.w11"
    res = {}
    for body in re.findall(r"(?m)^" + sel + r"\{(.*?)\}", css, re.S):
        res.update(split_decls(body))
    return res

def hex_color(value):
    """CSS colour -> WinUI `#AARRGGBB`."""
    v = value.strip()
    if v.startswith("#"):
        h = v[1:]
        if len(h) == 3: h = "".join(c * 2 for c in h)
        if len(h) != 6: raise SystemExit("cannot parse colour: " + value)
        return "#FF" + h.upper()
    m = re.fullmatch(r"rgba?\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*(?:,\s*([\d.]+))?\s*\)", v)
    if not m: raise SystemExit("cannot parse colour: " + value)
    r, g, b = (int(float(m.group(i)) + 0.5) for i in (1, 2, 3))
    a = int(float(m.group(4)) * 255 + 0.5) if m.group(4) is not None else 255
    return "#%02X%02X%02X%02X" % (a, r, g, b)

def parse_cubic(value):
    m = re.fullmatch(r"cubic-bezier\(\s*([\d.\-]+)\s*,\s*([\d.\-]+)\s*,\s*([\d.\-]+)\s*,\s*([\d.\-]+)\s*\)", value.strip())
    if not m: raise SystemExit("cannot parse easing: " + value)
    return ",".join(num(float(x)) for x in m.groups())

def num(x):
    s = ("%g" % x)
    return s

def ms(seconds):
    return int(round(float(seconds) * 1000))

def family_list(value):
    items = [x.strip().strip('"') for x in value.split(",")]
    return ", ".join(x for x in items if x.lower() not in FONT_WEB_ONLY)

def parse_shared(css):
    """Palette-independent tokens of the Windows layer."""
    start = css.find("BeepBar per Windows 11")
    if start < 0: raise SystemExit("win.css: Windows layer marker not found")
    layer = css[start:]
    t = {}
    m = re.search(r"Raggi: (\d+) \(controlli\) · (\d+) \(", layer)
    if not m: raise SystemExit("win.css: radii comment not found")
    t["radius_control"], t["radius_overlay"] = int(m.group(1)), int(m.group(2))
    m = re.search(r"Tratto (\d+) px", layer)
    if not m: raise SystemExit("win.css: stroke comment not found")
    t["stroke"] = int(m.group(1))
    w, wd = parse_w11(css), parse_w11(css, dark=True)
    for k in ("focus", "ease", "ease-in", "spring", "spring-soft", "fade", "slide", "roll", "hl", "f-disp", "t-cap", "t-body", "t-sub", "t-title"):
        if k not in w and not (k == "focus"): raise SystemExit("win.css: missing .w11 token --" + k)
    ffam = re.search(r"(?m)^\.w11\{[^}]*?font-family:([^;}]+)", layer[layer.find(".w11{"):], re.S)
    if not ffam: raise SystemExit("win.css: .w11 font-family not found")
    t["font_text"], t["font_display"] = family_list(ffam.group(1)), family_list(w["f-disp"])
    t["focus_light"], t["focus_dark"] = hex_color(w["focus"]), hex_color(wd["focus"])
    # literals of the last colour layer that no variable holds; a later rule wins, as in the browser
    def last(pattern, what):
        found = re.findall(pattern, layer, re.M)
        if not found: raise SystemExit("win.css: %s not found" % what)
        return found[-1]
    color = r"(#[0-9a-f]{3,6}|rgba?\([^)]*\))"
    for mode, sel in (("light", r"^\.main"), ("dark", r"^\.w11\.dark \.main")):
        t["content_" + mode] = [hex_color(c) for c in last(sel + r"\{background:linear-gradient\(180deg," + color + "," + color + r"\)", sel)]
    t["rim_light"], t["rim_dark"] = (hex_color(re.search(r"rgba\([^)]*\)", v["hl"]).group(0)) for v in (w, wd))
    t["pane_dark"] = hex_color(last(r"^\.w11\.dark \.pane\{background:" + color, "dark .pane"))
    t["badge_ink_dark"] = hex_color(last(r"^\.w11\.dark \.bdg\.n\{color:" + color, "dark .bdg.n"))
    t["warn_badge_ink"] = hex_color(last(r"^\.bdg\.w\{[^}]*?(?<![-\w])color:" + color, ".bdg.w"))
    t["easing"] = [("Out", parse_cubic(w["ease"])), ("In", parse_cubic(w["ease-in"])), ("Spring", parse_cubic(w["spring"])),
                   ("SpringSoft", parse_cubic(w["spring-soft"])), ("Fade", parse_cubic(w["fade"]))]
    sl = re.fullmatch(r"([\d.]+)s\s+(cubic-bezier\(.*\))", w["slide"]); ro = re.fullmatch(r"([\d.]+)s\s+(cubic-bezier\(.*\))", w["roll"])
    if not sl or not ro: raise SystemExit("win.css: --slide/--roll format changed")
    t["slide"], t["roll"] = (ms(sl.group(1)), parse_cubic(sl.group(2))), (ms(ro.group(1)), parse_cubic(ro.group(2)))
    # type ramp: --t-* (size/line height) and the display `font:` shorthands
    ramp = {}
    for key, name in (("t-cap", "Caption"), ("t-body", "Body"), ("t-sub", "Subtitle"), ("t-title", "Title")):
        s, lh = re.fullmatch(r"(\d+)px/(\d+)px", w[key]).groups()
        ramp[name] = (int(s), int(lh), 400 if name in ("Caption", "Body") else 600, "text" if name in ("Caption", "Body") else "display")
    for wt, s, lh in re.findall(r"font:(\d+) (\d+)px/(\d+)px var\(--f-disp\)", layer):
        name = RAMP_NAMES.get((int(s), int(lh)), "Size%s" % s)
        ramp.setdefault(name, (int(s), int(lh), int(wt), "display"))
    ramp.setdefault("CaptionStrong", (ramp["Caption"][0], ramp["Caption"][1], 600, "text"))   # 12 px / 600: section headers, pills, badges
    ramp["BodyStrong"] = ramp.get("BodyStrong", (14, 20, 600, "text"))
    t["ramp"] = sorted(ramp.items(), key=lambda kv: (kv[1][0], kv[1][1], kv[1][2], kv[0]))
    # spacing and durations used repeatedly in the Windows layer (the macOS layer before it is not Windows)
    pal_end = layer.find("/*PAL:END*/")
    body = layer[:layer.find("/*PAL:BEGIN")] + (layer[pal_end:] if pal_end >= 0 else "")
    counts = {}
    for mm in re.finditer(r"(?<![-\w])(?:gap|padding|margin)(?:-[a-z]+)?:([^;}]+)", body):
        for v in re.findall(r"(?<![\w.])(\d+)px", mm.group(1)): counts[int(v)] = counts.get(int(v), 0) + 1
    t["spaces"] = sorted(v for v, n in counts.items() if n >= SPACE_MIN_USES and v > 0)
    dur = {}
    for mm in re.finditer(r"(?:transition|animation)[^:{};]*:([^;}]*)", body):
        for v in re.findall(r"(?<![\w.\-])(\.?\d+(?:\.\d+)?)s\b", mm.group(1)): dur[ms(v)] = dur.get(ms(v), 0) + 1
    t["durations"] = sorted(v for v, n in dur.items() if n >= DURATION_MIN_USES)
    return t

def parse_proto(proto):
    """Palette names, order and the ten course colours per palette from WinPrototipo.dc.html."""
    names = dict(re.findall(r"(\w+): '([^']+)'", re.search(r"const NAMES = \{(.*?)\};", proto, re.S).group(1)))
    order = re.findall(r"'(\w+)'", re.search(r"const ORDER = \[(.*?)\];", proto, re.S).group(1))
    block = re.search(r"const PALS = \{(.*?)\n    \};", proto, re.S).group(1)
    course = {}
    for m in re.finditer(r"(\w+): \[(.*?)\](?:,\n|\n)", block + "\n", re.S):
        items = re.findall(r"\['\w+', '(#[0-9A-Fa-f]{6})', '(#[0-9A-Fa-f]{6})'\]", m.group(2))
        course[m.group(1)] = items
    return names, order, course

def check_proto(proto, pals):
    """Stops when the clickable prototype disagrees with win.css or PALETTES."""
    names, order, course = parse_proto(proto)
    if [(p, names[p]) for p in order if p in pals] != [(p, n) for p, n in PALETTES.items() if p in pals]:
        raise SystemExit("PALETTES differs from NAMES/ORDER in WinPrototipo.dc.html")
    for pid in pals:
        if pid not in course or len(course[pid]) != 10: raise SystemExit("palette %s: PALS lacks ten course colours" % pid)
        for i, pair in enumerate(course[pid], 1):
            for mode, want in zip(("light", "dark"), pair):   # PALS lists (light, dark)
                if hex_color(pals[pid][mode]["k%d" % i])[3:] != want[1:].upper():
                    raise SystemExit("palette %s/%s: --k%d differs from PALS in WinPrototipo.dc.html" % (pid, mode, i))

# ------------------------------------------------------------------ XAML output

def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")

# WinUI draws these with the accent laid lightly, stronger on the left
WASHED = ["ListViewItemBackgroundSelected", "ListViewItemBackgroundSelectedPointerOver", "ListViewItemBackgroundSelectedPressed", "MenuFlyoutItemBackgroundPointerOver"]

def toward(color, end, share):
    """color-mix() of an opaque colour with black (0) or white (255)."""
    return "#FF" + "".join("%02X" % int(int(color[i:i + 2], 16) * share + end * (1 - share) + .5) for i in (3, 5, 7))

def faded(color, share):
    return "#%02X%s" % (int(255 * share + .5), color[3:])

def gradient(key, end, colors):
    return ['<LinearGradientBrush x:Key="%s" StartPoint="0,0" EndPoint="%s">' % (key, end)] + ['  <GradientStop Offset="%d" Color="%s"/>' % (i, c) for i, c in enumerate(colors)] + ["</LinearGradientBrush>"]

def palette_dictionary(pid, mode, vars_):
    known = {k for k, _ in COLORS} | {k for k, _ in ACCENT_RAMP} | SKIPPED
    unknown = sorted(set(vars_) - known)
    if unknown: raise SystemExit("win.css: palette %s/%s has unmapped tokens %s (add them to gen-tokens.py)" % (pid, mode, ", ".join("--" + u for u in unknown)))
    values = {}
    for css_name, token in COLORS:
        if css_name not in vars_: raise SystemExit("win.css: palette %s/%s lacks --%s" % (pid, mode, css_name))
        values[token] = hex_color(vars_[css_name])
    lines = []
    for _, token in COLORS:
        lines.append('<Color x:Key="Bb%sColor">%s</Color>' % (token, values[token]))
        lines.append('<SolidColorBrush x:Key="Bb%sBrush" Color="%s"/>' % (token, values[token]))
    lines.append("<!-- WinUI overrides: the system accent is the palette's own accent (navy in Politecnico, graphite in Classica); BbNew* means new -->")
    for css_name, key in ACCENT_RAMP:
        if css_name not in vars_: raise SystemExit("win.css: palette %s/%s lacks --%s" % (pid, mode, css_name))
        # WinUI's own controls resolve AccentFillColorDefaultBrush inside WinUI, so the override below does not reach
        # them: they take SystemAccentColorDark1 in light (already the accent) and Light2 in dark,
        # where links take Light3.
        value = values["Accent"] if mode == "dark" and key in ("SystemAccentColorLight2", "SystemAccentColorLight3") else hex_color(vars_[css_name])
        lines.append('<Color x:Key="%s">%s</Color>' % (key, value))
    for key, token in OVERRIDES:
        lines.append('<SolidColorBrush x:Key="%s" Color="%s"/>' % (key, values[token]))
    lines.append("<!-- the same in Look.Make -->")
    accent, dark = values["Accent"], mode == "dark"
    button = (accent, toward(accent, 0, .86)) if dark else (toward(accent, 255, .88), accent)
    wash = [faded(accent, share) for share in ((.20, .12) if dark else (.11, .06))]
    lines += gradient("AccentButtonBackground", "0,1", button)
    for key in WASHED: lines += gradient(key, "1,0", wash)
    return lines

def wrap(header_note, body_lines):
    out = ["<!-- %s -->" % HEADER, "<!-- %s -->" % header_note, "<ResourceDictionary %s>" % XMLNS]
    out += ["  " + l for l in body_lines]
    out.append("</ResourceDictionary>")
    return "\n".join(out) + "\n"

def palette_file(pid, display, modes):
    body = ["<ResourceDictionary.ThemeDictionaries>"]
    for mode, key in (("light", "Light"), ("dark", "Dark")):
        body.append('  <ResourceDictionary x:Key="%s">' % key)
        body += ["    " + l for l in palette_dictionary(pid, mode, modes[mode])]
        body.append("  </ResourceDictionary>")
    body.append("</ResourceDictionary.ThemeDictionaries>")
    return wrap("palette %s (%s): merge exactly one Palette.*.xaml; same keys in every palette" % (display, pid), body)

def contrast_file():
    roles = {token: role for role, tokens in CONTRAST.items() for token in tokens.split()}
    overrides = {key: role for role, keys in CONTRAST_OVERRIDES.items() for key in keys.split()}
    missing = sorted({t for _, t in COLORS} - set(roles) | {k for k, _ in OVERRIDES} - set(overrides))
    if missing: raise SystemExit("no system colour for %s (add them to CONTRAST in gen-tokens.py)" % ", ".join(missing))
    # {ThemeResource}: another contrast theme changes the system colours while the app runs.
    brush = lambda key, role: '<SolidColorBrush x:Key="%s" Color="{ThemeResource SystemColor%sColor}"/>' % (key, role)
    color = lambda key, role: '<StaticResource x:Key="%s" ResourceKey="SystemColor%sColor"/>' % (key, role)
    lines = []
    for token in [t for _, t in COLORS] + ["Focus"]:
        role = roles.get(token, "WindowText")
        lines += [color("Bb%sColor" % token, role), brush("Bb%sBrush" % token, role)]
    lines.append(brush("BbContentBrush", "Window"))   # a gradient of Tokens.xaml
    lines += [color(key, "Highlight") for _, key in ACCENT_RAMP]
    lines += [brush(key, overrides[key]) for key, _ in OVERRIDES]
    lines += [brush(key, role) for role, keys in CONTRAST_STATES.items() for key in keys]
    body = ["<ResourceDictionary.ThemeDictionaries>", '  <ResourceDictionary x:Key="HighContrast">'] + ["    " + l for l in lines]
    body += ["  </ResourceDictionary>", "</ResourceDictionary.ThemeDictionaries>"]
    return wrap("contrast themes of Windows, the same for every palette: merge after Tokens.xaml and the palette", body)

def tokens_file(t):
    L = []
    L.append("<!-- fonts -->")
    L.append('<FontFamily x:Key="BbFontText">%s</FontFamily>' % esc(t["font_text"]))
    L.append('<FontFamily x:Key="BbFontDisplay">%s</FontFamily>' % esc(t["font_display"]))
    for w, name in sorted(WEIGHTS.items()):
        L.append('<FontWeight x:Key="BbFontWeight%s">%s</FontWeight>' % (name, XAML_WEIGHT[name]))
    L.append("<!-- type ramp: size, line height (px), weight; Bb<Step>TextStyle applies all of them -->")
    for name, (size, lh, wt, fam) in t["ramp"]:
        if wt not in WEIGHTS: raise SystemExit("font weight %d is not mapped" % wt)
        L.append('<x:Double x:Key="BbType%sSize">%d</x:Double>' % (name, size))
        L.append('<x:Double x:Key="BbType%sLineHeight">%d</x:Double>' % (name, lh))
        L.append('<FontWeight x:Key="BbType%sWeight">%s</FontWeight>' % (name, XAML_WEIGHT[WEIGHTS[wt]]))
    for name, (size, lh, wt, fam) in t["ramp"]:
        L.append('<Style x:Key="Bb%sTextStyle" TargetType="TextBlock">' % name)
        L.append('  <Setter Property="FontFamily" Value="{StaticResource %s}"/>' % ("BbFontText" if fam == "text" else "BbFontDisplay"))
        L.append('  <Setter Property="FontSize" Value="{StaticResource BbType%sSize}"/>' % name)
        L.append('  <Setter Property="FontWeight" Value="{StaticResource BbType%sWeight}"/>' % name)
        L.append('  <Setter Property="LineHeight" Value="{StaticResource BbType%sLineHeight}"/>' % name)
        L.append("</Style>")
    L.append("<!-- shape -->")
    L.append('<CornerRadius x:Key="BbRadiusControl">%d</CornerRadius>' % t["radius_control"])
    L.append('<CornerRadius x:Key="BbRadiusOverlay">%d</CornerRadius>' % t["radius_overlay"])
    L.append('<Thickness x:Key="BbStrokeThin">%d</Thickness>' % t["stroke"])
    L.append("<!-- spacing used at least %d times in gap/padding/margin -->" % SPACE_MIN_USES)
    for v in t["spaces"]:
        L.append('<x:Double x:Key="BbSpace%d">%d</x:Double>' % (v, v))
    L.append("<!-- motion: durations in ms, easings as KeySpline strings -->")
    for v in t["durations"]:
        L.append('<x:Double x:Key="BbMotion%dMs">%d</x:Double>' % (v, v))
    L.append('<x:Double x:Key="BbMotionSlideMs">%d</x:Double>' % t["slide"][0])
    L.append('<x:Double x:Key="BbMotionRollMs">%d</x:Double>' % t["roll"][0])
    for name, spline in t["easing"]:
        L.append('<x:String x:Key="BbEase%s">%s</x:String>' % (name, spline))
    L.append('<x:String x:Key="BbEaseSlide">%s</x:String>' % t["slide"][1])
    L.append('<x:String x:Key="BbEaseRoll">%s</x:String>' % t["roll"][1])
    L.append("<!-- colours that are the same in every palette -->")
    L.append('<Color x:Key="BbRimLightColor">%s</Color>' % t["rim_light"])
    L.append('<Color x:Key="BbRimDarkColor">%s</Color>' % t["rim_dark"])
    for name, value in (("PaneDark", t["pane_dark"]), ("BadgeInkDark", t["badge_ink_dark"]), ("WarnBadgeInk", t["warn_badge_ink"])):
        L.append('<SolidColorBrush x:Key="Bb%sBrush" Color="%s"/>' % (name, value))
    L.append("<ResourceDictionary.ThemeDictionaries>")
    for key, color, content in (("Light", t["focus_light"], t["content_light"]), ("Dark", t["focus_dark"], t["content_dark"])):
        L.append('  <ResourceDictionary x:Key="%s">' % key)
        L.append('    <Color x:Key="BbFocusColor">%s</Color>' % color)
        L.append('    <SolidColorBrush x:Key="BbFocusBrush" Color="%s"/>' % color)
        L.append('    <LinearGradientBrush x:Key="BbContentBrush" StartPoint="0,0" EndPoint="0,1">')
        for offset, stop in enumerate(content): L.append('      <GradientStop Offset="%d" Color="%s"/>' % (offset, stop))
        L.append('    </LinearGradientBrush>')
        L.append("  </ResourceDictionary>")
    L.append("</ResourceDictionary.ThemeDictionaries>")
    return wrap("palette-independent tokens", L)

def generate(css, proto):
    """Returns {relative file name: text}."""
    pals = parse_palettes(css)
    unknown = sorted(set(pals) - set(PALETTES))
    if unknown: raise SystemExit("win.css: palettes %s have no name (add them to PALETTES)" % ", ".join(unknown))
    if proto: check_proto(proto, pals)
    shared = parse_shared(css)
    out = {"Tokens.xaml": tokens_file(shared), "HighContrast.xaml": contrast_file()}
    for pid in (p for p in PALETTES if p in pals):
        out["Palette.%s.xaml" % PALETTES[pid]] = palette_file(pid, PALETTES[pid], pals[pid])
    return out

def main(argv=None):
    root = pathlib.Path(__file__).resolve().parents[2]
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--check", action="store_true", help="exit 1 if the committed output is stale")
    ap.add_argument("--root", default=str(root))
    ap.add_argument("--css", help="win.css (default: docs/new-ui/design/win.css)")
    ap.add_argument("--proto", help="WinPrototipo.dc.html, to compare (default: the one in docs/new-ui/design, if any)")
    ap.add_argument("--out", help="output folder (default: windows/app/BeepBar.App/Theme)")
    args = ap.parse_args(argv)
    r = pathlib.Path(args.root)
    css = pathlib.Path(args.css or r / "docs/new-ui/design/win.css").read_text(encoding="utf-8")
    proto_file = pathlib.Path(args.proto or r / "docs/new-ui/design/WinPrototipo.dc.html")
    proto = proto_file.read_text(encoding="utf-8") if args.proto or proto_file.exists() else None
    out_dir = pathlib.Path(args.out or r / "windows/app/BeepBar.App/Theme")
    files = generate(css, proto)
    if args.check:
        stale = [n for n, text in files.items() if not (out_dir / n).exists() or (out_dir / n).read_text(encoding="utf-8") != text]
        stale += [p.name for p in sorted(out_dir.glob("Palette.*.xaml")) if p.name not in files]   # its palette left win.css
        for n in stale: print("stale: %s (from the repository root run `python3 scripts/windows/gen-tokens.py`; delete a palette that win.css no longer has)" % (out_dir / n), file=sys.stderr)
        if stale: return 1
        print("tokens up to date (%d files)" % len(files))
        return 0
    out_dir.mkdir(parents=True, exist_ok=True)
    for n, text in files.items():
        (out_dir / n).write_text(text, encoding="utf-8"); print("wrote", out_dir / n)
    return 0

if __name__ == "__main__":
    sys.exit(main())
