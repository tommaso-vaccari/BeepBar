"""Tests for parity.py. Synthetic images only.

Run from the repo root: python -m unittest scripts/windows/test_parity.py
"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import parity  # noqa: E402

W, H = 100, 60  # CSS px of the window; the reference is at 2x


def make_image(seed, size):
    rng = np.random.default_rng(seed)
    return Image.fromarray(rng.integers(0, 256, (size[1], size[0], 3), dtype=np.uint8))


class ParityTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        root = Path(self._tmp.name)
        self.ref, self.run = root / "ref", root / "run"
        self.ref.mkdir()
        (self.run / "app").mkdir(parents=True)
        # Board is 200x120 CSS; the window is the region at (20, 10) of size 100x60.
        self.map = root / "map.json"
        self.map.write_text(json.dumps({"boards": {"B1": {
            "title": "t", "dark": True, "board": [200, 120], "window": [20, 10, W, H]}}}))
        board_img = make_image(1, (400, 240))
        board_img.save(self.ref / "B1.png")
        # An app capture identical to the reference window crop.
        self.crop = board_img.crop((40, 20, 40 + W * 2, 20 + H * 2))

    def run_tool(self, boards="B1"):
        return parity.main(["--run", str(self.run), "--boards", boards,
                            "--ref", str(self.ref), "--map", str(self.map)])

    def metrics(self):
        return json.loads((self.run / "report" / "B1.metrics.json").read_text())

    def test_identical(self):
        self.crop.save(self.run / "app" / "B1.png")
        self.assertEqual(self.run_tool(), 0)
        m = self.metrics()
        self.assertEqual(m["diff_pct"], 0)
        self.assertEqual(m["ssim"], 1)
        self.assertTrue((self.run / "report" / "report.html").exists())
        self.assertTrue((self.run / "report" / "B1.png").exists())

    def test_different_image_scores_lower(self):
        make_image(2, self.crop.size).save(self.run / "app" / "B1.png")
        self.assertEqual(self.run_tool(), 0)
        m = self.metrics()
        self.assertGreater(m["diff_pct"], 50)
        self.assertLess(m["ssim"], 0.5)

    def test_100_percent_dpi_capture_is_rescaled(self):
        # A 1 px/DIP capture of a flat image matches the 2x flat reference.
        Image.new("RGB", (400, 240), (10, 20, 30)).save(self.ref / "B1.png")
        Image.new("RGB", (W, H), (10, 20, 30)).save(self.run / "app" / "B1.png")
        self.assertEqual(self.run_tool(), 0)
        m = self.metrics()
        self.assertEqual(m["diff_pct"], 0)
        self.assertEqual(m["app_scale"], 1.0)

    def test_geometry_offsets_missing_and_extra(self):
        self.crop.save(self.run / "app" / "B1.png")
        (self.ref / "B1.boxes.json").write_text(json.dumps({
            "board": "B1", "width": 200, "height": 120,
            "elements": [{"name": "window", "x": 20, "y": 10, "w": W, "h": H},
                         {"name": "nav.home", "x": 30, "y": 20, "w": 40, "h": 10},
                         {"name": "gone", "x": 50, "y": 30, "w": 5, "h": 5},
                         # Outside the captured window (board desktop): never expected in the app.
                         {"name": "desktop.taskbar", "x": 0, "y": 110, "w": 200, "h": 10}]}))
        # Window-relative reference nav.home is (10, 10); the app has it 3 DIP right, 1 wider.
        (self.run / "app" / "B1.boxes.json").write_text(json.dumps({
            "scale": 2.0,
            "elements": [{"name": "window", "x": 0, "y": 0, "w": W, "h": H},
                         {"name": "nav.home", "x": 13, "y": 10, "w": 41, "h": 10},
                         {"name": "extra", "x": 1, "y": 1, "w": 1, "h": 1}]}))
        self.assertEqual(self.run_tool(), 0)
        g = self.metrics()["geometry"]
        nav = next(e for e in g["elements"] if e["name"] == "nav.home")
        self.assertEqual((nav["dx"], nav["dy"], nav["dw"], nav["dh"]), (3, 0, 1, 0))
        self.assertTrue(nav["flagged"])
        self.assertEqual(g["max_abs_offset"], 3)
        self.assertEqual(g["flagged"], ["nav.home"])
        self.assertEqual(g["missing_in_app"], ["gone"])
        self.assertEqual(g["extra_in_app"], ["extra"])

    def test_unknown_board_fails(self):
        self.assertEqual(self.run_tool("Nope"), parity.EXIT_UNKNOWN)

    def test_missing_capture_is_not_captured(self):
        self.assertEqual(self.run_tool(), 0)
        data = json.loads((self.run / "report" / "metrics.json").read_text())
        self.assertEqual(data["boards"][0]["status"], "not captured")
        self.assertIn("Not captured", (self.run / "report" / "report.html").read_text())

    def test_missing_reference_is_harness_error(self):
        (self.ref / "B1.png").unlink()
        self.crop.save(self.run / "app" / "B1.png")
        self.assertEqual(self.run_tool(), parity.EXIT_ERROR)

    def test_deterministic(self):
        make_image(3, self.crop.size).save(self.run / "app" / "B1.png")
        self.run_tool()
        first = (self.run / "report" / "metrics.json").read_bytes()
        self.run_tool()
        self.assertEqual(first, (self.run / "report" / "metrics.json").read_bytes())


if __name__ == "__main__":
    unittest.main()
