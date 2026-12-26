"""Tests for parity.py. Synthetic images only.

Run from the repo root: python -m unittest scripts/windows/test_parity.py
"""
import json
import sys
import tempfile
import unittest
import unittest.mock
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

    def test_bounds_of_the_repository_serve_images_from_elsewhere(self):
        """The design branch has no boxes: without this the report says "geometry n/a" and nobody notices."""
        self.crop.save(self.run / "app" / "B1.png")
        box = {"scale": 2, "elements": [{"name": "nav", "x": 5, "y": 5, "w": 10, "h": 10}]}
        (self.run / "app" / "B1.boxes.json").write_text(json.dumps(box))
        elsewhere = self.run / "boxes"
        elsewhere.mkdir()
        (elsewhere / "B1.boxes.json").write_text(json.dumps(box))
        with unittest.mock.patch.object(parity, "REFERENCE_BOXES", elsewhere):
            self.assertEqual(self.run_tool(), 0)
        self.assertEqual(self.metrics()["geometry"]["max_abs_offset"], 0)

    def test_every_board_of_the_app_has_reference_bounds(self):
        names = [n for n in (Path(parity.__file__).parent / "parity-app-boards.txt").read_text().split("\n") if n and n[0] != "#"]
        self.assertEqual([n for n in names if not (parity.REFERENCE_BOXES / f"{n}.boxes.json").exists()], [])

    def test_several_boards_are_compared_like_one(self):
        self.crop.save(self.run / "app" / "B1.png")
        self.run_tool()
        alone = self.metrics()
        boards = json.loads(self.map.read_text())["boards"]
        self.map.write_text(json.dumps({"boards": boards | {"B2": boards["B1"]}}))
        make_image(1, (400, 240)).save(self.ref / "B2.png")
        make_image(4, self.crop.size).save(self.run / "app" / "B2.png")
        self.assertEqual(self.run_tool("B2,B1"), 0)
        self.assertEqual(self.metrics(), alone)
        data = json.loads((self.run / "report" / "metrics.json").read_text())
        self.assertEqual([b["board"] for b in data["boards"]], ["B1", "B2"])


class SelfTestTests(unittest.TestCase):
    """The page the app draws for --parity SelfTest, here drawn by the test."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.run = Path(self._tmp.name)
        (self.run / "app").mkdir()

    def capture(self, scale=1.5, **moved):
        """moved: names (with "window" as is, others without "selftest.") -> (dx, dy, dw, dh)."""
        page = {n: tuple(a + b for a, b in zip(v[:4], moved.get(n.removeprefix("selftest."), (0,) * 4))) + (v[4],)
                for n, v in parity.SELF_TEST.items()}
        img = None
        for x, y, w, h, colour in page.values():
            img = img or Image.new("RGB", (round(w * scale), round(h * scale)), colour)
            img.paste(colour, tuple(round(v * scale) for v in (x, y, x + w, y + h)))
        img.save(self.run / "app" / "SelfTest.png")
        self.elements = [dict(zip(("name", "x", "y", "w", "h"), (n, *v[:4]))) for n, v in page.items()]
        self.write_boxes(scale)

    def write_boxes(self, scale):
        (self.run / "app" / "SelfTest.boxes.json").write_text(json.dumps({"scale": scale, "elements": self.elements}))

    def result(self):
        return parity.main(["--run", str(self.run), "--self-test"])

    def test_exact_capture_passes_at_every_scale(self):
        for scale in (1, 1.25, 1.5, 1.75, 2):
            self.capture(scale)
            self.assertEqual(self.result(), parity.EXIT_OK, scale)

    def test_a_wrong_fixture_value_fails(self):
        self.capture(progress=(0, 0, 4, 0))
        self.assertEqual(self.result(), parity.EXIT_ERROR)

    def test_bounds_must_match_the_picture(self):
        self.capture()
        self.elements[1]["x"] += 1
        self.write_boxes(1.5)
        self.assertEqual(self.result(), parity.EXIT_ERROR)

    def test_a_missing_element_fails(self):
        self.capture()
        del self.elements[-1]
        self.write_boxes(1.5)
        self.assertEqual(self.result(), parity.EXIT_ERROR)

    def test_a_wrong_size_fails(self):
        self.capture(window=(0, 0, 20, 0))
        self.assertEqual(self.result(), parity.EXIT_ERROR)

    def test_no_capture_fails(self):
        self.assertEqual(self.result(), parity.EXIT_ERROR)


class BoardListTests(unittest.TestCase):
    def test_every_board_the_app_shows_has_a_mockup(self):
        here = Path(__file__).resolve().parent
        listed = [b for b in (here / "parity-app-boards.txt").read_text(encoding="utf-8").splitlines() if not b.startswith("#")]
        boards = json.loads((here / "parity-boards.json").read_text(encoding="utf-8"))["boards"]
        self.assertTrue(listed)
        self.assertEqual(listed, sorted(set(listed)))
        self.assertEqual([b for b in listed if b not in boards], [])


if __name__ == "__main__":
    unittest.main()
