#!/usr/bin/env python3
"""Offline check of the minimal ffmpeg build against the commands lecture-audio enhancement runs (#491).

    python windows/ffmpeg/test_ffmpeg.py --ffmpeg out/ffmpeg-x64/ffmpeg.exe [--report report.md]

The fixture is 3 x 30 s of a fragmented MP4 (init.mp4 + seg0..2.m4s), the layout Webex serves, with
synthetic noise and a pulsed tone: no real lecture. Filter chains are read from AudioEnhancement.swift,
so the build is checked against the filters the app really asks for; the argument lists mirror
`AudioEnhancement`'s functions of the same name.

Regenerate the fixture (any full ffmpeg):
    ffmpeg -f lavfi -i color=c=gray:s=64x36:r=5:d=90 -f lavfi -i anoisesrc=d=90:c=pink:r=48000:a=0.05:seed=491
      -f lavfi -i sine=f=220:r=48000:d=90
      -filter_complex "[2]tremolo=f=4:d=0.9,volume=2[s];[1][s]amix=inputs=2:duration=shortest[a]"
      -map 0:v -map "[a]" -c:v libx264 -preset veryslow -g 150 -keyint_min 150 -c:a aac -b:a 32k -ac 1
      -max_interleave_delta 0 -f hls -hls_segment_type fmp4 -hls_time 30 -hls_playlist_type vod
      -hls_fmp4_init_filename init.mp4 -hls_segment_filename seg%d.m4s index.m3u8
"""
import argparse
import ctypes
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = Path(__file__).resolve().parent / "fixtures"
SWIFT = ROOT / "Sources/BeepbarCore/Recordings/AudioEnhancement.swift"
RATE = 48000
QUIET = ["-hide_banner", "-nostdin", "-nostats", "-loglevel", "error", "-protocol_whitelist", "file,concat"]


def chain(name: str) -> str:
    match = re.search(rf'static let {name} = "([^"\\]+)"', SWIFT.read_text(encoding="utf-8"))
    if not match:
        sys.exit(f"{name} not found in {SWIFT}")
    return match.group(1)


def usage(process: subprocess.Popen) -> tuple[float, int]:
    """CPU seconds (user + system) and peak resident bytes of a finished Windows process."""
    from ctypes import wintypes

    class Counters(ctypes.Structure):
        _fields_ = [("cb", wintypes.DWORD), ("PageFaultCount", wintypes.DWORD)] + [
            (n, ctypes.c_size_t) for n in (
                "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage", "QuotaPagedPoolUsage",
                "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage", "PagefileUsage", "PeakPagefileUsage")]

    handle = wintypes.HANDLE(int(process._handle))
    times = [wintypes.FILETIME() for _ in range(4)]
    if not ctypes.windll.kernel32.GetProcessTimes(handle, *map(ctypes.byref, times)):
        raise ctypes.WinError()
    cpu = sum((t.dwHighDateTime << 32 | t.dwLowDateTime) / 1e7 for t in times[2:])
    counters = Counters(cb=ctypes.sizeof(Counters))
    if not ctypes.windll.psapi.GetProcessMemoryInfo(handle, ctypes.byref(counters), counters.cb):
        raise ctypes.WinError()
    return cpu, counters.PeakWorkingSetSize


def run(ffmpeg: Path, arguments: list[str]) -> tuple[float, float, int]:
    """Wall seconds, CPU seconds and peak bytes of one successful run."""
    command = [str(ffmpeg), *arguments]
    start = time.perf_counter()
    if os.name == "nt":
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL)
        status = process.wait(timeout=60)
        wall = time.perf_counter() - start
        cpu, peak = usage(process)
    else:  # for running the script against a system ffmpeg while developing it
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL)
        _, raw, resources = os.wait4(process.pid, 0)
        wall = time.perf_counter() - start
        status = process.returncode = os.waitstatus_to_exitcode(raw)
        cpu, peak = resources.ru_utime + resources.ru_stime, resources.ru_maxrss * 1024
    if status != 0:
        sys.exit(f"ffmpeg exited with {status}: {command}")
    return wall, cpu, peak


def audio_times(ts: Path) -> list[float]:
    """PTS in seconds of every audio PES packet in an MPEG-TS file."""
    data = ts.read_bytes()
    times = []
    for i in range(0, len(data) - 187, 188):
        packet = data[i:i + 188]
        if packet[0] != 0x47 or not packet[1] & 0x40:  # payload unit start
            continue
        offset = 4 + (1 + packet[4] if packet[3] & 0x20 else 0)
        pes = packet[offset:]
        if len(pes) < 14 or pes[:3] != b"\0\0\1" or not 0xC0 <= pes[3] <= 0xDF or not pes[7] & 0x80:
            continue
        p = pes[9:14]
        times.append(((p[0] >> 1 & 7) << 30 | p[1] << 22 | (p[2] >> 1) << 15 | p[3] << 7 | p[4] >> 1) / 90000)
    return times


def first_packet(report: str) -> float:
    num, den = map(int, re.search(r"^#tb 0: (\d+)/(\d+)", report, re.M).groups())
    pts = next(int(line.split(",")[1]) for line in report.splitlines() if line and not line.startswith("#"))
    return pts * num / den


def check(condition: bool, message: str) -> None:
    if not condition:
        sys.exit(f"FAIL: {message}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ffmpeg", required=True, type=Path)
    parser.add_argument("--report", type=Path, help="append the measurements as Markdown")
    options = parser.parse_args()
    ffmpeg = options.ffmpeg.resolve()
    rows = []

    with tempfile.TemporaryDirectory(prefix="beepbar ffmpeg ") as temporary:  # a space, as in "C:\Users\A B"
        work = Path(temporary)
        for name in ("init.mp4", "seg0.m4s", "seg1.m4s", "seg2.m4s"):
            shutil.copy(FIXTURES / name, work / name)
        concat = lambda *names: "concat:" + "|".join(str(work / n) for n in ("init.mp4", *names))

        starts = []
        for k in range(3):
            report = work / f"probe{k}.txt"
            measured = run(ffmpeg, [*QUIET, "-copyts", "-i", concat(f"seg{k}.m4s"), "-map", "0:a:0", "-c", "copy",
                                    "-frames:a", "1", "-f", "framecrc", "-y", str(report)])
            starts.append(first_packet(report.read_text()))
            if k == 1:
                rows.append(("probe", *measured, report.stat().st_size))
        start, end = starts[1], starts[2]
        check(29 < end - start < 31, f"segment 1 spans {start}..{end}")

        def check_segment(output: Path) -> None:
            times = audio_times(output)
            check(bool(times), f"{output.name} has no audio")
            # A PES packet holds several AAC frames, so the last one starts up to ~0.7 s before the end.
            check(abs(times[0] - start) < 0.1 and end - 1 < times[-1] < end + 0.1,
                  f"{output.name} audio runs {times[0]:.3f}..{times[-1]:.3f}, expected {start:.3f}..{end:.3f}")

        encode_tail = ["-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-muxdelay", "0", "-muxpreload", "0", "-f", "mpegts", "-y"]
        span = f"atrim=start={start:.6f}:end={end:.6f}"

        output = work / "filtered.ts"
        measured = run(ffmpeg, [*QUIET, "-copyts", "-i", concat("seg1.m4s"), "-i", concat("seg0.m4s", "seg1.m4s", "seg2.m4s"),
                                "-map", "0:v:0?", "-map", "1:a:0", "-c:v", "copy", "-af", f"{chain('filterChain')},{span}",
                                *encode_tail, str(output)])
        check_segment(output)
        rows.append(("segment, filterChain", *measured, output.stat().st_size))

        first, begin, stop = round(starts[0] * RATE), round(start * RATE), round(end * RATE)
        wav = work / "decoded.wav"
        measured = run(ffmpeg, [*QUIET, "-copyts", "-i", concat("seg0.m4s", "seg1.m4s", "seg2.m4s"), "-map", "0:a:0", "-af",
                                f"aresample={RATE},aresample=async=1:first_pts={first},"
                                f"atrim=start_sample={begin - first}:end_sample={stop - first},"
                                "aformat=sample_fmts=flt:channel_layouts=mono",
                                "-c:a", "pcm_f32le", "-f", "wav", "-y", str(wav)])
        data = wav.read_bytes()
        at = data.index(b"data") + 8
        raw = data[at:]
        check(len(raw) == (stop - begin) * 4, f"decoded {len(raw) // 4} samples, expected {stop - begin}")
        rows.append(("isolation decode", *measured, wav.stat().st_size))

        levelled = work / "levelled.raw"
        levelled.write_bytes(raw)
        output = work / "levelled.ts"
        measured = run(ffmpeg, [*QUIET, "-copyts", "-i", concat("seg1.m4s"), "-f", "f32le", "-ar", str(RATE), "-ac", "1",
                                "-i", str(levelled), "-map", "0:v:0?", "-map", "1:a:0", "-c:v", "copy",
                                "-af", f"asetpts=(N+{begin})/SR/TB,{chain('levelledChain')},{span}", *encode_tail, str(output)])
        check_segment(output)
        rows.append(("segment, levelledChain", *measured, output.stat().st_size))

    version = subprocess.run([str(ffmpeg), "-version"], capture_output=True, text=True, check=True).stdout
    if os.name == "nt":
        for forbidden in ("--enable-gpl", "--enable-nonfree", "--enable-version3"):
            check(forbidden not in version, f"built with {forbidden}")
        check("--disable-network" in version, "built with network support")

    lines = [f"### {version.splitlines()[0]}", "", f"ffmpeg binary: {ffmpeg.stat().st_size:,} bytes. 30 s segment.", "",
             "| run | wall s | CPU s | peak MiB | output bytes |", "|---|---|---|---|---|"]
    lines += [f"| {n} | {w:.3f} | {c:.3f} | {p / 2**20:.1f} | {s:,} |" for n, w, c, p, s in rows]
    text = "\n".join(lines) + "\n"
    print(text)
    if options.report:
        with options.report.open("a", encoding="utf-8") as report:
            report.write(text)


if __name__ == "__main__":
    main()
