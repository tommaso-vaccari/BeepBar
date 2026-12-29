#!/usr/bin/env python3
"""Plays a lecture made here in the real player on the real page (Debug build) and measures it.

The lecture is an HLS stream that ffmpeg makes and this script serves on the loopback: no account and no network. The
budget of #490 is the time from a stream that is known to its first frame, 1 s: "first-frame" is the first lecture after
the app has started, "warm" the ones after it.

    py scripts/windows/measure-playback.py [--runs 5] [--app PATH/BeepBar.exe]

Needs ffmpeg on PATH, and a quiet machine for numbers to report. Exit 1 when a run fails or the budget is missed.
"""
import argparse, functools, http.server, os, pathlib, statistics, subprocess, sys, tempfile, threading

ROOT = pathlib.Path(__file__).resolve().parents[2]
APP = ROOT / "windows/app/BeepBar.App/bin/x64/Debug/net10.0-windows10.0.22621.0/win-x64/BeepBar.exe"
BUDGET_MS = 1000


class Quiet(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".m3u8": "application/vnd.apple.mpegurl", ".ts": "video/mp2t"}

    def log_message(self, *_):
        pass

    def do_GET(self):
        """Under /over/ the address is over, under /soon/ the last minute is."""
        _, _, place = self.path.rpartition("/")
        segment = place.removeprefix("lecture").removesuffix(".ts")
        if self.path.startswith("/over/") or self.path.startswith("/soon/") and segment.isdigit() and int(segment) >= 20:
            self.send_error(403)
            return
        self.path = "/" + place
        super().do_GET()

    def handle(self):
        try:
            super().handle()
        except ConnectionError:
            pass  # a seek drops the segment that was on its way


def make(folder: pathlib.Path) -> None:
    """Three minutes of a slide with a clock and a tone, in the size and with the segments of a Webex recording."""
    subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=15", "-f", "lavfi", "-i", "sine=frequency=330:sample_rate=48000",
                    "-t", "180", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "90", "-c:a", "aac", "-f", "hls", "-hls_time", "6",
                    "-hls_playlist_type", "vod", str(folder / "lecture.m3u8")], check=True)


def main() -> int:
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("--runs", type=int, default=5)
    options.add_argument("--app", type=pathlib.Path, default=APP)
    chosen = options.parse_args()
    results: dict[str, list[int]] = {}
    with tempfile.TemporaryDirectory() as made:
        folder = pathlib.Path(made)
        make(folder)
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=made))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        environment = {**os.environ, "BEEPBAR_TEST_STREAM": f"http://127.0.0.1:{server.server_port}/lecture.m3u8", "BEEPBAR_TEST_APP_DATA_DIR": str(folder / "data")}
        for run in range(chosen.runs):
            done = subprocess.run([chosen.app, "--parity", "WinLecture", "--snapshot", str(folder / "page.png"), "--check-preview"], env=environment, capture_output=True, text=True, timeout=120)
            if done.returncode != 0 or "playback-check passed" not in done.stdout:
                print(f"run {run + 1} failed (exit {done.returncode})\n{done.stdout}{done.stderr}", file=sys.stderr)
                return 1
            for line in done.stdout.splitlines():
                name, _, value = line.partition(" ")
                if value.isdigit():
                    results.setdefault(name, []).append(int(value))
        server.shutdown()
    for name, values in results.items():
        print(f"{name:12} median {statistics.median(values):.0f}  max {max(values)}  {values}")
    missed = statistics.median(results["first-frame"]) > BUDGET_MS
    print(f"first frame within {BUDGET_MS} ms: {'NO' if missed else 'yes'}")
    return 1 if missed else 0


if __name__ == "__main__":
    sys.exit(main())
