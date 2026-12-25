#!/usr/bin/env python3
"""Loopback stand-in for Webex (player link, stream API, HLS stream) used by playback-synthetic.sh.

No external network, no account, no user data. `--delay-ms` is added to every answer to model a
round trip; the clip is generated once with ffmpeg (silent audio, tiny video).
"""
import argparse
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

UUID = "0123456789abcdef0123456789abcdef"


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    delay = 0.0
    root = ""
    requests = 0
    port = 0

    def handle_error(self, request, client_address):
        pass  # AVPlayer abandons connections it no longer needs


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, status, body=b"", headers=None):
        self.send_response(status)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.server.requests += 1
        time.sleep(self.server.delay)
        url = urllib.parse.urlsplit(self.path)
        if url.path.endswith("/ldr.php"):
            self.send(302, headers={"Location": f"https://politecnicomilano.webex.com/recordingservice/sites/politecnicomilano/recording/playback/{UUID}"})
        elif url.path == f"/webappng/api/v1/recordings/{UUID}/stream":
            hls = "https://nfg1wss.webex.com/nbr/clip/index.m3u8"
            body = json.dumps({"downloadRecordingInfo": {"downloadInfo": {"hlsURL": hls}}, "recordName": "Synthetic", "duration": 120000}).encode()
            self.send(200, body, {"Content-Type": "application/json"})
        elif url.path.startswith("/hls/"):
            path = os.path.join(self.server.root, os.path.basename(url.path))
            if not os.path.exists(path):
                self.send(404)
                return
            kind = "application/vnd.apple.mpegurl" if path.endswith(".m3u8") else "video/mp2t"
            with open(path, "rb") as f:
                self.send(200, f.read(), {"Content-Type": kind})
        else:
            self.send(404)


def make_clip(directory):
    subprocess.run([
        "ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=160x90:rate=10",
        "-f", "lavfi", "-i", "anullsrc=r=22050:cl=mono", "-t", "180", "-c:v", "libx264", "-preset", "ultrafast",
        "-g", "40", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "16k", "-f", "hls", "-hls_time", "4",
        "-hls_playlist_type", "vod", "-hls_segment_filename", os.path.join(directory, "s%03d.ts"),
        os.path.join(directory, "index.m3u8")], check=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("executable")
    p.add_argument("--runs", type=int, default=7)
    p.add_argument("--delays", default="0,80", help="comma separated milliseconds added to every answer")
    p.add_argument("--resume", type=float, default=95.0)
    a = p.parse_args()
    with tempfile.TemporaryDirectory(prefix="beepbar-playback-synthetic.") as work:
        make_clip(work)
        server = Server(("127.0.0.1", 0), Handler)
        server.root = work
        server.port = server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            for delay in [int(x) for x in a.delays.split(",")]:
                server.delay = delay / 1000
                result = subprocess.run([a.executable, str(server.port), str(a.runs), str(a.resume), str(delay)], text=True, capture_output=True, timeout=600)
                sys.stderr.write(result.stderr)
                if result.returncode:
                    raise RuntimeError(f"bench failed ({result.returncode})")
                sys.stdout.write(result.stdout)
                sys.stdout.flush()
        finally:
            server.shutdown()
            server.server_close()
