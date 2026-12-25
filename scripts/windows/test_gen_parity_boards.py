#!/usr/bin/env python3
"""Tests for gen-parity-boards.py on a small synthetic design folder. No clocks, no network."""
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location("gen", Path(__file__).with_name("gen-parity-boards.py"))
gen = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(gen)


def page(props):
    spec = {"$preview": {"x": 1}}
    spec.update({k: {"editor": "x", "default": v} for k, v in props.items()})
    raw = json.dumps(spec).replace("&", "&amp;").replace("'", "&#39;")
    return "<html><body><script data-dc-script data-props='%s'></script></body></html>" % raw


def boxes(board, **named):
    return {"board": board, "width": 1, "height": 1,
            "elements": [{"name": n, "selector": "x", "x": r[0], "y": r[1], "w": r[2], "h": r[3]} for n, r in named.items()]}


class Fixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.design, self.boxes, self.out = root / "design", root / "boxes", root / "parity-boards.json"
        self.design.mkdir(); self.boxes.mkdir()
        art = lambda f, w, h, t: {"file": f, "x": 0, "y": 0, "w": w, "h": h, "title": t}
        (self.design / "canvas.json").write_text(json.dumps({"artboards": [
            art("WinSettingsDark.dc.html", 1440, 900, "Settings"),
            art("WinTray.dc.html", 440, 660, "Tray"),
            art("WinSheet.dc.html", 520, 520, "Sheet"),
            art("WinSheetDark.dc.html", 520, 520, "Sheet dark"),
            art("AppHome.dc.html", 1440, 900, "Mac board, ignored"),
            art("Windows.dc.html", 9999, 9999, "Overview, ignored"),
        ]}))
        base = {"screen": "home", "overlay": "none", "frame": "desktop", "dark": False}
        (self.design / "WinSettingsDark.dc.html").write_text(page(dict(base, overlay="settings", dark=True)))
        (self.design / "WinTray.dc.html").write_text(page(dict(base, frame="panel")))
        (self.design / "WinSheet.dc.html").write_text(page({}))
        (self.design / "WinSheetDark.dc.html").write_text("<html></html>")
        for name, data in {
            "WinSettingsDark": boxes("WinSettingsDark", window=(56, 22, 1328, 808), **{"tray.panel": (1, 2, 3, 4)}),
            "WinTray": boxes("WinTray", **{"tray.panel": (24, 12, 404, 588)}),
            "WinSheet": boxes("WinSheet", **{"sheet.notification.stack": (5, 6, 7, 8), "sheet.notification.title[0]": (0, 0, 1, 1)}),
        }.items():
            (self.boxes / (name + ".boxes.json")).write_text(json.dumps(data))

    def build(self):
        return gen.build(self.design, self.boxes)["boards"]


class BuildTests(Fixture):
    def test_only_windows_boards_sorted(self):
        self.assertEqual(list(self.build()), ["WinSettingsDark", "WinSheet", "WinSheetDark", "WinTray"])

    def test_window_board(self):
        b = self.build()["WinSettingsDark"]
        self.assertEqual((b["kind"], b["page"], b["dark"]), ("window", "settings", True))
        self.assertEqual(b["window"], [56, 22, 1328, 808])
        self.assertEqual(b["flyout"], [1, 2, 3, 4])
        self.assertEqual(b["board"], [1440, 900])
        self.assertEqual(b["props"]["overlay"], "settings")
        self.assertEqual(b["title"], "Settings")

    def test_tray_board_uses_panel_rect(self):
        b = self.build()["WinTray"]
        self.assertEqual((b["kind"], b["page"]), ("tray", "home"))
        self.assertEqual(b["window"], [24, 12, 404, 588])
        self.assertNotIn("flyout", b)

    def test_sheet_boards(self):
        sheets = self.build()
        b = sheets["WinSheet"]
        self.assertEqual((b["kind"], b["window"]), ("sheet", [0, 0, 520, 520]))
        self.assertNotIn("page", b)
        self.assertNotIn("props", b)
        self.assertEqual(b["regions"], {"sheet.notification.stack": [5, 6, 7, 8]})
        self.assertTrue(sheets["WinSheetDark"]["dark"])  # no data-props at all
        self.assertFalse(b["dark"])

    def test_missing_window_box_is_an_error(self):
        (self.boxes / "WinTray.boxes.json").write_text(json.dumps(boxes("WinTray")))
        with self.assertRaises(SystemExit):
            self.build()


class CheckTests(Fixture):
    def run_main(self, *extra):
        return gen.main(["--design", str(self.design), "--boxes", str(self.boxes), "--out", str(self.out), *extra])

    def test_generate_then_check(self):
        self.assertEqual(self.run_main("--check"), 1)  # no file yet
        self.assertEqual(self.run_main(), 0)
        self.assertEqual(self.run_main("--check"), 0)
        self.assertEqual(self.out.read_text(), self.out.read_text())  # stable

    def test_output_is_deterministic(self):
        self.run_main()
        first = self.out.read_text()
        self.run_main()
        self.assertEqual(first, self.out.read_text())

    def test_check_detects_stale(self):
        self.run_main()
        (self.boxes / "WinTray.boxes.json").write_text(json.dumps(boxes("WinTray", **{"tray.panel": (0, 0, 1, 1)})))
        self.assertEqual(self.run_main("--check"), 1)


class PropsTests(unittest.TestCase):
    def test_parse_props_unescapes_and_drops_preview(self):
        self.assertEqual(gen.parse_props(page({"a": "it's", "b": 2})), {"a": "it's", "b": 2})

    def test_parse_props_absent(self):
        self.assertIsNone(gen.parse_props("<html></html>"))


if __name__ == "__main__":
    unittest.main()
