#!/usr/bin/env python3
"""Compare Windows app captures with the Mac-rendered reference boards (#477).

    python scripts/windows/parity.py --run <dir> [--boards A,B] [--ref DIR] [--map FILE]
    python scripts/windows/parity.py --run <dir> --self-test

Inputs
  <run>/app/<Board>.png         window-only capture, at the capture's DPI scale
  <run>/app/<Board>.boxes.json  optional {"scale":2.0,"elements":[{name,x,y,w,h}]}, DIP, window-relative
  <ref>/<Board>.webp|png        reference at 2x (CSS size in manifest.json)
  <ref>/<Board>.boxes.json      optional, CSS px in board space
  <map>                         board -> {"window": [x, y, w, h]} (CSS px, region the capture corresponds to)

Outputs in <run>/report/: <Board>.png (reference | app | diff), <Board>.metrics.json,
metrics.json (all boards) and report.html.

The score is a signal, not a gate: exit 0 when the comparison ran, 1 for harness errors
(unreadable inputs, missing reference), 2 for unknown boards or a bad command line.
--self-test checks the capture instead, and there any difference fails (exit 1): <run>/app/SelfTest.png shows a page of
known colours and positions (SELF_TEST below, drawn by windows/app/BeepBar.App/Harness/SelfTestPage.cs).
Only Pillow and numpy are used. Output is deterministic (sorted keys, no timestamps).
"""
from __future__ import annotations

import argparse
import html
import json
import os
import sys
from concurrent.futures import ProcessPoolExecutor
from itertools import repeat
from pathlib import Path

import numpy as np
from PIL import Image

# A pixel counts as "significantly different" when its largest per-channel absolute
# difference exceeds this (0-255). 24 (~9 %) ignores antialiasing/gamma noise but keeps
# real colour and layout changes.
DIFF_THRESHOLD = 24
# SSIM: grayscale (Rec. 601 luma), uniform 7x7 window, L=255, K1=0.01, K2=0.03, valid
# windows only, score = mean of the local SSIM map.
SSIM_WIN = 7
SSIM_C1 = (0.01 * 255) ** 2
SSIM_C2 = (0.03 * 255) ** 2
# Per-element geometry is flagged above this many DIP.
OFFSET_FLAG_DIP = 2.0
EXIT_OK, EXIT_ERROR, EXIT_UNKNOWN = 0, 1, 2
THUMB_WIDTH = 1400
REFERENCE_BOXES = Path(__file__).resolve().parents[2] / "docs/windows/parity/reference"
# The self-test page in DIP: name -> (x, y, w, h, colour). Every number is a multiple of 20, so that no edge falls
# inside a pixel at 100, 125, 150, 175 or 200 %. The last two widths come through the harness: the progress of the
# TRAY model (0.5 of 360) read from the fixture engine, and the hour of its fixed clock (10) in 20 DIP steps.
SELF_TEST = {
    "window": (0, 0, 400, 300, (32, 64, 96)),
    "selftest.block[0]": (20, 40, 100, 60, (255, 0, 0)),
    "selftest.block[1]": (200, 120, 60, 40, (0, 255, 0)),
    "selftest.progress": (20, 240, 180, 20, (0, 0, 255)),
    "selftest.clock": (20, 200, 200, 20, (255, 255, 0)),
}


class HarnessError(Exception):
    pass


def load_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        raise HarnessError(f"cannot read {path}: {e}") from e


def load_rgb(path: Path) -> Image.Image:
    """Open as RGB, compositing any alpha over white so both sides compare like for like."""
    try:
        img = Image.open(path)
        img.load()
    except Exception as e:  # Pillow raises many types
        raise HarnessError(f"cannot read image {path}: {e}") from e
    if img.mode in ("RGBA", "LA", "P"):
        img = img.convert("RGBA")
        bg = Image.new("RGBA", img.size, (255, 255, 255, 255))
        img = Image.alpha_composite(bg, img)
    return img.convert("RGB")


def ssim(a: np.ndarray, b: np.ndarray) -> float:
    """Mean SSIM of two equal-size RGB uint8 arrays (see constants above)."""
    def gray(x):
        return x[..., :3].astype(np.float64) @ np.array([0.299, 0.587, 0.114])
    x, y = gray(a), gray(b)
    h, w = x.shape
    n = SSIM_WIN
    if h < n or w < n:
        return 1.0 if np.array_equal(x, y) else 0.0

    def box_mean(m):
        # Summed-area table -> mean over every n x n window.
        s = np.zeros((h + 1, w + 1))
        s[1:, 1:] = m.cumsum(0).cumsum(1)
        return (s[n:, n:] - s[:-n, n:] - s[n:, :-n] + s[:-n, :-n]) / (n * n)

    mx, my = box_mean(x), box_mean(y)
    vx = box_mean(x * x) - mx * mx
    vy = box_mean(y * y) - my * my
    cov = box_mean(x * y) - mx * my
    m = ((2 * mx * my + SSIM_C1) * (2 * cov + SSIM_C2)) / (
        (mx * mx + my * my + SSIM_C1) * (vx + vy + SSIM_C2))
    return float(m.mean())


def diff_maps(ref: np.ndarray, app: np.ndarray):
    d = np.abs(ref.astype(np.int16) - app.astype(np.int16)).max(axis=2)
    return d, d > DIFF_THRESHOLD


def heatmap(ref: Image.Image, d: np.ndarray) -> Image.Image:
    """Reference in washed-out gray, differences overlaid yellow (small) to red (large)."""
    base = np.asarray(ref.convert("L"), dtype=np.float64) * 0.35 + 255 * 0.65
    out = np.stack([base] * 3, axis=-1)
    t = np.clip(d / 255.0, 0, 1)[..., None]
    hot = np.where(d[..., None] > DIFF_THRESHOLD,
                   np.array([255, 0, 0]) * t + np.array([255, 200, 0]) * (1 - t), out)
    return Image.fromarray(hot.astype(np.uint8))


def side_by_side(ref, app, heat) -> Image.Image:
    gap = 12
    w, h = ref.size
    sheet = Image.new("RGB", (w * 3 + gap * 2, h), (128, 128, 128))
    for i, im in enumerate((ref, app, heat)):
        sheet.paste(im, (i * (w + gap), 0))
    return sheet


def compare_boxes(ref_boxes, app_boxes, window):
    """Per-element offsets in DIP. Reference boxes are board-space CSS px; they are made
    window-relative by subtracting the window origin. Offset = app - reference."""
    wx, wy, ww, wh = window
    # Only reference elements inside the captured region can exist in the app capture: the board's
    # desktop taskbar, or a flyout drawn next to the window, are not part of it (0.5 px rounding slack).
    ref = {e["name"]: e for e in ref_boxes.get("elements", [])
           if e["x"] >= wx - 0.5 and e["y"] >= wy - 0.5
           and e["x"] + e["w"] <= wx + ww + 0.5 and e["y"] + e["h"] <= wy + wh + 0.5}
    app = {e["name"]: e for e in app_boxes.get("elements", [])}
    elements = []
    for name in sorted(ref.keys() & app.keys()):
        r, a = ref[name], app[name]
        off = {"dx": a["x"] - (r["x"] - wx), "dy": a["y"] - (r["y"] - wy),
               "dw": a["w"] - r["w"], "dh": a["h"] - r["h"]}
        off = {k: round(float(v), 2) for k, v in off.items()}
        worst = max(abs(v) for v in off.values())
        elements.append({"name": name, **off, "max_abs": worst,
                         "flagged": worst > OFFSET_FLAG_DIP})
    return {
        "elements": elements,
        "max_abs_offset": max((e["max_abs"] for e in elements), default=0.0),
        "flagged": [e["name"] for e in elements if e["flagged"]],
        "missing_in_app": sorted(ref.keys() - app.keys()),
        "extra_in_app": sorted(app.keys() - ref.keys()),
        "flag_threshold_dip": OFFSET_FLAG_DIP,
    }


def find_reference(ref_dir: Path, board: str):
    for ext in (".webp", ".png"):
        p = ref_dir / (board + ext)
        if p.exists():
            return p
    return None


def compare_board(board, entry, ref_dir: Path, app_dir: Path, out_dir: Path, manifest):
    """Returns a metrics dict. status is "compared" or "not captured"."""
    meta = manifest.get(board, {})
    result = {"board": board, "title": entry.get("title") or meta.get("title", ""),
              "dark": bool(entry.get("dark", meta.get("dark", False)))}
    app_png = app_dir / f"{board}.png"
    if not app_png.exists():
        return {**result, "status": "not captured"}
    ref_path = find_reference(ref_dir, board)
    if ref_path is None:
        raise HarnessError(f"no reference image for board {board} in {ref_dir}")

    ref_full = load_rgb(ref_path)
    board_w, board_h = entry.get("board") or [meta.get("width"), meta.get("height")]
    if not board_w:
        board_w, board_h = ref_full.width / 2, ref_full.height / 2
    ref_scale = ref_full.width / board_w
    window = entry.get("window") or [0, 0, board_w, board_h]
    wx, wy, ww, wh = window
    ref = ref_full.crop((round(wx * ref_scale), round(wy * ref_scale),
                         round((wx + ww) * ref_scale), round((wy + wh) * ref_scale)))

    app_boxes = None
    app_boxes_path = app_dir / f"{board}.boxes.json"
    if app_boxes_path.exists():
        app_boxes = load_json(app_boxes_path)
    app_orig = load_rgb(app_png)
    app = app_orig
    # Pixels per DIP of the capture: stated in the boxes file, else inferred from width.
    app_scale = float((app_boxes or {}).get("scale") or app.width / ww)
    # Bring the app to the reference's pixel scale (resampling only when they differ).
    if abs(app_scale - ref_scale) > 1e-6:
        k = ref_scale / app_scale
        app = app.resize((max(1, round(app.width * k)), max(1, round(app.height * k))),
                         Image.LANCZOS)
    size_mismatch = app.size != ref.size
    # Compare on the reference canvas; app content outside it is cut, a shortfall shows as
    # white-vs-content difference (and is reported via size_mismatch).
    canvas = Image.new("RGB", ref.size, (255, 255, 255))
    canvas.paste(app.crop((0, 0) + ref.size), (0, 0))
    ra, aa = np.asarray(ref), np.asarray(canvas)
    d, mask = diff_maps(ra, aa)
    pct = float(mask.mean() * 100)
    s = ssim(ra, aa)

    out_dir.mkdir(parents=True, exist_ok=True)
    sheet = side_by_side(ref, canvas, heatmap(ref, d))
    sheet.save(out_dir / f"{board}.png")
    thumb = sheet.resize((THUMB_WIDTH, round(sheet.height * THUMB_WIDTH / sheet.width)),
                         Image.LANCZOS)
    thumb.save(out_dir / f"{board}.thumb.png")

    result.update({
        "status": "compared",
        "compare_size_px": list(ref.size),
        "app_size_px_as_captured": list(app_orig.size),
        "app_scale": round(app_scale, 4),
        "reference_scale": round(ref_scale, 4),
        "size_mismatch": size_mismatch,
        "diff_pct": round(pct, 3),
        "diff_threshold": DIFF_THRESHOLD,
        "ssim": round(s, 5),
        # Single sortable number: SSIM in percent. Diff % is shown next to it.
        "score": round(s * 100, 2),
        "geometry": None,
    })
    # The design branch has the images and this one the bounds, so they are often in two places.
    ref_boxes_path = ref_dir / f"{board}.boxes.json"
    if not ref_boxes_path.exists():
        ref_boxes_path = REFERENCE_BOXES / f"{board}.boxes.json"
    if app_boxes is not None and ref_boxes_path.exists():
        result["geometry"] = compare_boxes(load_json(ref_boxes_path), app_boxes, window)
    return result


def render_html(results, out_dir: Path):
    rows, uncaptured = [], []
    for r in results:
        if r["status"] != "compared":
            uncaptured.append(r["board"])
            continue
        g = r["geometry"]
        geo = "geometry n/a"
        if g:
            geo = (f"max |offset| {g['max_abs_offset']:.2f} DIP; flagged {len(g['flagged'])}; "
                   f"missing {len(g['missing_in_app'])}; extra {len(g['extra_in_app'])}")
        flagged = ""
        if g and (g["flagged"] or g["missing_in_app"]):
            items = [f"{e['name']} (dx {e['dx']}, dy {e['dy']}, dw {e['dw']}, dh {e['dh']})"
                     for e in g["elements"] if e["flagged"]]
            items += [f"{n} (missing in app)" for n in g["missing_in_app"]]
            flagged = "<ul>" + "".join(f"<li>{html.escape(i)}</li>" for i in items) + "</ul>"
        mism = " &middot; size mismatch" if r["size_mismatch"] else ""
        rows.append(
            f'<section data-score="{r["score"]}" data-diff="{r["diff_pct"]}" '
            f'data-name="{html.escape(r["board"])}"><h2>{html.escape(r["board"])} '
            f'<small>{"dark" if r["dark"] else "light"}{mism}</small></h2>'
            f'<p>{html.escape(r["title"])}<br>score (SSIM %) <b>{r["score"]}</b> &middot; '
            f'diff pixels <b>{r["diff_pct"]}%</b> (&gt; {r["diff_threshold"]}/255) &middot; '
            f'{geo}</p>{flagged}<a href="{r["board"]}.png">'
            f'<img loading="lazy" src="{r["board"]}.thumb.png" alt="reference | app | diff"></a>'
            f'</section>')
    missing = ("<h2>Not captured</h2><ul>" +
               "".join(f"<li>{html.escape(b)}</li>" for b in uncaptured) + "</ul>") if uncaptured else ""
    doc = f"""<!doctype html><meta charset="utf-8"><title>BeepBar parity report</title>
<style>body{{font:14px system-ui;margin:20px;background:#fafafa}}section{{margin:0 0 28px}}
img{{max-width:100%;border:1px solid #bbb}}small{{color:#666;font-weight:normal}}
button{{margin-right:6px}}h2{{margin:8px 0 2px}}</style>
<h1>BeepBar parity report</h1>
<p>{sum(r["status"] == "compared" for r in results)} compared, {len(uncaptured)} not captured.
Each image: reference | app | diff heatmap. The score is a signal, not a gate.
Sort: <button onclick="s('score',1)">worst score first</button>
<button onclick="s('diff',-1)">most diff first</button>
<button onclick="s('name',1)">name</button></p>
<div id="b">{''.join(rows)}</div>{missing}
<script>function s(k,d){{var b=document.getElementById('b'),a=[].slice.call(b.children);
a.sort(function(x,y){{var p=x.dataset[k],q=y.dataset[k];
return k=='name'?p.localeCompare(q):d*(parseFloat(p)-parseFloat(q))}});
a.forEach(function(e){{b.appendChild(e)}})}}</script>"""
    (out_dir / "report.html").write_text(doc, encoding="utf-8")


def self_test(app_dir: Path) -> list[str]:
    """What the captured self-test page has wrong; empty when the capture is exact."""
    image = np.asarray(load_rgb(app_dir / "SelfTest.png"))
    boxes = load_json(app_dir / "SelfTest.boxes.json")
    scale = float(boxes["scale"])
    problems = []
    expected = None
    for x, y, w, h, colour in SELF_TEST.values():  # the window comes first
        if expected is None:
            expected = np.zeros((round(h * scale), round(w * scale), 3), np.uint8)
        expected[round(y * scale):round((y + h) * scale), round(x * scale):round((x + w) * scale)] = colour
    if image.shape != expected.shape:
        problems.append(f"the capture is {image.shape[1]}x{image.shape[0]} px, expected {expected.shape[1]}x{expected.shape[0]}")
    elif wrong := int((image != expected).any(axis=2).sum()):
        problems.append(f"{wrong} pixels have the wrong colour")
    found = {e["name"]: (e["x"], e["y"], e["w"], e["h"]) for e in boxes["elements"]}
    for name in sorted(SELF_TEST.keys() | found.keys()):
        want, got = SELF_TEST.get(name, (None,) * 5)[:4], found.get(name)
        if got is None or want[0] is None or max(abs(a - b) for a, b in zip(want, got)) > 0.01:
            problems.append(f"{name}: expected {want if name in SELF_TEST else 'nothing'}, captured {got}")
    return problems


def compare_all(names, board_map, ref_dir: Path, app_dir: Path, out_dir: Path, manifest):
    """Boards do not depend on each other: about a second of one core each."""
    work = (names, [board_map[b] for b in names], repeat(ref_dir), repeat(app_dir), repeat(out_dir), repeat(manifest))
    workers = min(4, os.cpu_count() or 1, len(names))
    if workers <= 1:
        return list(map(compare_board, *work))
    with ProcessPoolExecutor(workers) as pool:
        return list(pool.map(compare_board, *work))


def main(argv=None) -> int:
    here = Path(__file__).resolve().parent
    repo = here.parent.parent
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--run", required=True, type=Path)
    ap.add_argument("--boards", help="comma-separated board names (default: every board in the map)")
    ap.add_argument("--ref", type=Path, default=repo / "docs/windows/parity/reference")
    ap.add_argument("--map", type=Path, default=here / "parity-boards.json")
    ap.add_argument("--self-test", action="store_true", help="check the captured self-test page instead of the boards")
    args = ap.parse_args(argv)

    try:
        if args.self_test:
            problems = self_test(args.run / "app")
            print("\n".join(["self-test failed:", *problems]) if problems else "self-test: the capture is exact")
            return EXIT_ERROR if problems else EXIT_OK
        board_map = load_json(args.map).get("boards", {})
        manifest_path = args.ref / "manifest.json"
        manifest = {m["board"]: m for m in load_json(manifest_path)} if manifest_path.exists() else {}
        names = [b.strip() for b in args.boards.split(",") if b.strip()] if args.boards else sorted(board_map)
        unknown = [b for b in names if b not in board_map]
        if unknown:
            print(f"error: unknown board(s): {', '.join(unknown)} (not in {args.map})", file=sys.stderr)
            return EXIT_UNKNOWN
        out_dir = args.run / "report"
        results = compare_all(sorted(set(names)), board_map, args.ref, args.run / "app", out_dir, manifest)
        out_dir.mkdir(parents=True, exist_ok=True)
        for r in results:
            if r["status"] == "compared":
                (out_dir / f"{r['board']}.metrics.json").write_text(
                    json.dumps(r, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        (out_dir / "metrics.json").write_text(
            json.dumps({"boards": results}, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        render_html(results, out_dir)
    except HarnessError as e:
        print(f"error: {e}", file=sys.stderr)
        return EXIT_ERROR

    for r in results:
        if r["status"] == "compared":
            g = r["geometry"]
            extra = f" max_offset={g['max_abs_offset']}" if g else ""
            print(f"{r['board']}: score={r['score']} diff={r['diff_pct']}%{extra}")
        else:
            print(f"{r['board']}: not captured")
    print(f"report: {out_dir / 'report.html'}")
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main())
