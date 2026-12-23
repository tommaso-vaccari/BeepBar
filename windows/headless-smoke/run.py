"""Exercise the exported C ABI against a held loopback course response."""
import http.server
import os
from pathlib import Path
import json
import subprocess
import tempfile
import threading

repo = Path(__file__).resolve().parents[2]
bin_dir = Path(subprocess.check_output(["swift", "build", "--disable-sandbox", "--show-bin-path"], cwd=repo, text=True).strip())
with tempfile.TemporaryDirectory(prefix="beepbar-c-abi-") as directory:
    temp = Path(directory)
    marker, root, database = temp / "listing-held", temp / "root", temp / "sync.sqlite"
    release = threading.Event()
    mode = "lifecycle"
    followed = threading.Event()
    arrived = threading.Event()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            followed.set()
            self.send_error(400)

        def do_POST(self):
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            if mode != "lifecycle":
                arrived.set()
                self.send_response(302 if mode == "redirect" else 200)
                if mode == "redirect":
                    self.send_header("Location", "/unexpected-second-request")
                self.send_header("Content-Type", "application/json")
                if mode in ("redirect", "size-cap"):
                    self.send_header("Content-Length", str(2 * 1024 * 1024))
                self.end_headers()
                if mode == "stream-cap":
                    self.wfile.write(b" " * (1024 * 1024 + 16384))
                elif mode == "cancel-read":
                    self.wfile.write(b" " * 16384)
                    self.wfile.flush()
                    marker.touch()
                self.wfile.flush()
                # The client must terminate from headers while the body is withheld.
                release.wait(15)
                return
            if b"core_webservice_get_site_info" in body:
                body = b'{"userid":7,"siteurl":"https://webeep.polimi.it"}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            elif b"core_enrol_get_users_courses" in body:
                if not marker.exists():
                    marker.touch()
                    release.wait(15)
                    return
                payload = json.dumps([{"id": 1, "fullname": "Synthetic", "shortname": "S"}]).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
            else:
                self.send_error(400)

        def log_message(self, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    exe = temp / ("consumer.exe" if os.name == "nt" else "consumer")
    if os.name == "nt":
        libraries = list(bin_dir.glob("*BeepbarCore*.lib")) + list(bin_dir.glob("*BeepbarCore*.a"))
        if not libraries:
            raise RuntimeError(f"No BeepbarCore import library in {bin_dir}")
        link = [str(libraries[0])]
    else:
        link = ["-L", str(bin_dir), "-lBeepbarHeadless"]
    subprocess.run(["clang", "-I", str(repo / "Sources/BeepbarHeadless/include"),
                    str(Path(__file__).with_name("main.c")), *link, "-o", str(exe)], check=True)
    env = os.environ.copy()
    for key in ("PATH", "DYLD_LIBRARY_PATH", "LD_LIBRARY_PATH"):
        env[key] = str(bin_dir) + os.pathsep + env.get(key, "")
    try:
        subprocess.run([str(exe), str(server.server_port), str(root), str(database), str(marker)],
                       env=env, check=True, timeout=20)
        # Same held listing, but the consumer destroys the running handle instead of cancelling.
        marker.unlink(missing_ok=True)
        subprocess.run([str(exe), str(server.server_port), str(root), str(database), str(marker), "destroy"],
                       env=env, check=True, timeout=20)
        if os.name == "nt":
            for mode in ("redirect", "size-cap", "stream-cap", "cancel-read"):
                arrived.clear()
                marker.unlink(missing_ok=True)
                subprocess.run([str(exe), str(server.server_port), str(root), str(database),
                                str(marker), mode], env=env, check=True, timeout=8)
                if not arrived.is_set():
                    raise RuntimeError(f"{mode} did not reach the fixture")
            if followed.is_set():
                raise RuntimeError("Redirect target received a request")
        # 0.2 engine lifecycle (#463 slice 1). Links every 0.2 export, so a missing one fails here.
        engine_exe = temp / ("engine-smoke.exe" if os.name == "nt" else "engine-smoke")
        subprocess.run(["clang", "-I", str(repo / "Sources/BeepbarHeadless/include"),
                        str(Path(__file__).with_name("engine_smoke.c")), *link, "-o", str(engine_exe)], check=True)
        subprocess.run([str(engine_exe), str(temp / "engine-app"), str(temp / "engine-logs")],
                       env=env, check=True, timeout=20)
        if database.exists() or root.exists():
            raise RuntimeError("Cancellation created the database or root")
    finally:
        release.set()
        server.shutdown()
        server.server_close()
        thread.join()
