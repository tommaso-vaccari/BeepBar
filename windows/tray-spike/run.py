"""Build and exercise the tray proof with the Windows Swift build environment."""
import os
from pathlib import Path
import subprocess
import tempfile

if os.name != "nt":
    raise SystemExit("The tray proof requires Windows")

repo = Path(__file__).resolve().parents[2]
bin_dir = Path(subprocess.check_output(
    ["swift", "build", "--disable-sandbox", "--show-bin-path"], cwd=repo, text=True
).strip())
libraries = list(bin_dir.glob("*BeepbarCore*.lib")) + list(bin_dir.glob("*BeepbarCore*.a"))
if not libraries:
    raise SystemExit(f"Build BeepbarCore first; no import library found in {bin_dir}")
with tempfile.TemporaryDirectory(prefix="beepbar-tray-") as directory:
    executable = Path(directory) / "tray.exe"
    subprocess.run([
        "clang", "-std=c11", "-I", str(repo / "Sources/BeepbarHeadless/include"),
        str(repo / "windows/tray-spike/main.c"), str(libraries[0]),
        "-lshell32", "-luser32", "-lpsapi", "-o", str(executable),
    ], check=True)
    environment = os.environ.copy()
    environment["PATH"] = str(bin_dir) + os.pathsep + environment.get("PATH", "")
    subprocess.run([str(executable), "--self-test"], env=environment, check=True, timeout=30)
