#!/usr/bin/env python3
"""Turn an Instruments .trace of BeepBar into a JSON and Markdown "where the time goes" report.

Reads (through `xcrun xctrace export`, streamed from a pipe, never a full file on disk):
  potential-hangs, hitches, time-profile, os-signpost, and any network table the trace has.
It deliberately never exports `swiftui-updates`: a 2-minute run exceeded 6.7 GB.

Every table is parsed with a streaming iterparse, so memory stays bounded by the number of
distinct stacks, not by the number of samples. `--max-mib` caps the bytes read from any table.
Offline use and tests: `--from-xml DIR` reads DIR/<schema>.xml instead of calling xctrace.

Stack order assumption (checked on real traces): frame 0 is the leaf, the last frame the root.
"""
import argparse
import bisect
import collections
import json
import math
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import xml.etree.ElementTree as ET

SUBSYSTEM = "io.github.tvaccari.beepbar.performance"
PHASE_PREFIX = "ui.profile."
NEVER_EXPORT = ("swiftui-updates",)
DEFAULT_APP_PATTERN = r"(?i)beepbar"
MAIN_THREAD = re.compile(r"^Main Thread")
# Entry-point and run-loop frames sit under every main-thread sample; they would top every ranking.
ENTRY = re.compile(r"UIPerformanceMain|^main$|^start$|withExtendedLifetime|^NSApplicationMain$|applicationDidFinishLaunching")
THUNK = re.compile(r"^(partial apply for|specialized thunk for|thunk for|reabstraction thunk|protocol witness for)")


class TooLarge(Exception):
    pass


class CappedReader:
    """File-like wrapper that stops a runaway export instead of reading it all."""
    def __init__(self, stream, limit):
        self.stream, self.limit, self.read_bytes = stream, limit, 0

    def read(self, size=-1):
        data = self.stream.read(size)
        self.read_bytes += len(data)
        if self.limit and self.read_bytes > self.limit:
            raise TooLarge("table export exceeded %d MiB" % (self.limit // (1024 * 1024)))
        return data


# ---------------------------------------------------------------- xml model


class Value:
    __slots__ = ("tag", "text", "fmt", "kids", "stack", "frame")

    def __init__(self, tag, text=None, fmt=None):
        self.tag, self.text, self.fmt = tag, text, fmt
        self.kids, self.stack, self.frame = {}, None, None

    @property
    def label(self):
        return self.fmt if self.fmt is not None else (self.text or "")

    def number(self):
        try:
            return int(self.text)
        except (TypeError, ValueError):
            try:
                return float(self.text)
            except (TypeError, ValueError):
                return None


EMPTY = Value("", None, None)


class Interner:
    """Frames become small ints so a stack is a tuple of ints shared by all identical samples."""
    def __init__(self):
        self.ids, self.names, self.binaries = {}, [], []

    def frame(self, name, binary):
        key = (name, binary)
        found = self.ids.get(key)
        if found is None:
            found = self.ids[key] = len(self.names)
            self.names.append(name)
            self.binaries.append(binary)
        return found


class Registry:
    """xctrace writes each shared element once (id=) and later as <x ref=>; ids are document-global."""
    def __init__(self):
        self.values, self.binaries, self.interner = {}, {}, Interner()

    def visit(self, element):
        ref = element.get("ref")
        if ref is not None:
            return self.values.get(ref, EMPTY)
        tag = element.tag
        if tag == "frame":
            value = Value(tag)
            binary = ""
            for child in element:
                if child.tag == "binary":
                    if child.get("ref") is not None:
                        binary = self.binaries.get(child.get("ref"), "")
                    else:
                        binary = child.get("name") or ""
                        if child.get("id"):
                            self.binaries[child.get("id")] = binary
            value.frame = self.interner.frame(element.get("name") or element.get("addr") or "?", binary)
        elif tag in ("backtrace", "tagged-backtrace"):
            value = Value(tag)
            frames = []
            for child in element:
                visited = self.visit(child)
                if child.tag == "frame" and visited.frame is not None:
                    frames.append(visited.frame)
                elif visited.stack is not None:
                    frames.extend(visited.stack)
            value.stack = tuple(frames)
        else:
            value = Value(tag, element.text.strip() if element.text else None, element.get("fmt"))
            for child in element:
                visited = self.visit(child)
                value.kids.setdefault(child.tag, visited)
        if element.get("id"):
            self.values[element.get("id")] = value
        return value

    def fields(self, row):
        out = {}
        for child in row:
            value = self.visit(child)
            out.setdefault(child.tag, value)
        return out


def iter_rows(stream, registry):
    """Yield (schema, fields) per <row>, freeing each row after use (bounded memory)."""
    node = None
    schema = None
    for event, element in ET.iterparse(stream, events=("start", "end")):
        if event == "start":
            if element.tag == "node":
                node = element
            continue
        if element.tag == "schema":
            schema = element.get("name")
        elif element.tag == "row":
            yield schema, registry.fields(element)
            element.clear()
            if node is not None:
                try:
                    node.remove(element)
                except ValueError:
                    pass


# ---------------------------------------------------------------- sources


class XctraceSource:
    def __init__(self, trace, max_bytes, run=1):
        self.trace, self.max_bytes, self.run = trace, max_bytes, run

    def _stream(self, args):
        process = subprocess.Popen(["xcrun", "xctrace", "export", "--input", str(self.trace)] + args,
                                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return process

    def toc(self):
        process = self._stream(["--toc"])
        data = process.stdout.read()
        process.wait()
        if process.returncode:
            raise RuntimeError("xctrace export --toc failed (%d)" % process.returncode)
        return data

    def open(self, schema):
        if schema in NEVER_EXPORT:
            raise ValueError("refusing to export " + schema)
        xpath = '/trace-toc/run[@number="%d"]/data/table[@schema="%s"]' % (self.run, schema)
        process = self._stream(["--xpath", xpath])
        return _Closing(CappedReader(process.stdout, self.max_bytes), process)


class _Closing:
    def __init__(self, reader, process):
        self.reader, self.process = reader, process

    def read(self, size=-1):
        return self.reader.read(size)

    def close(self):
        try:
            self.process.stdout.close()
        finally:
            self.process.kill() if self.process.poll() is None else None
            self.process.wait()


class DirectorySource:
    """Pre-exported XML files: DIR/toc.xml and DIR/<schema>.xml."""
    def __init__(self, directory):
        self.directory = Path(directory)

    def toc(self):
        path = self.directory / "toc.xml"
        return path.read_bytes() if path.exists() else b"<trace-toc/>"

    def open(self, schema):
        if schema in NEVER_EXPORT:
            raise ValueError("refusing to export " + schema)
        path = self.directory / (schema + ".xml")
        if not path.exists():
            raise FileNotFoundError(schema)
        return open(path, "rb")


def parse_toc(data):
    root = ET.fromstring(data)
    target = root.find("./run/info/target/process")
    info = {"name": None, "pid": None, "exitStatus": None}
    if target is not None:
        info.update(name=target.get("name"), pid=target.get("pid"), exitStatus=target.get("return-exit-status"))
    schemas = []
    for table in root.iter("table"):
        if table.get("schema"):
            schemas.append(table.get("schema"))
    summary = root.find("./run/info/summary")
    duration = None
    if summary is not None:
        value = summary.findtext("duration")
        try:
            duration = float(value) if value else None
        except ValueError:
            duration = None
    return info, schemas, duration


def scan(source, schema, registry):
    """Yield fields of every row of `schema`; yields nothing if the table is unavailable."""
    try:
        stream = source.open(schema)
    except (FileNotFoundError, ValueError):
        return
    try:
        yield from (fields for _, fields in iter_rows(stream, registry))
    finally:
        close = getattr(stream, "close", None)
        if close:
            close()


# ---------------------------------------------------------------- helpers


def ns_to_ms(value):
    return value / 1_000_000.0


def percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, max(0, math.ceil(fraction * len(ordered)) - 1))]


def num(fields, *names):
    for name in names:
        value = fields.get(name)
        if value is not None:
            number = value.number()
            if number is not None:
                return number
    return None


def label(fields, *names):
    for name in names:
        value = fields.get(name)
        if value is not None and value.label:
            return value.label
    return ""


def pid_of(value):
    if value is None:
        return None
    pid = value.kids.get("pid")
    return pid.text if pid is not None else None


# ---------------------------------------------------------------- tables


def read_hangs(source, registry):
    hangs = []
    for fields in scan(source, "potential-hangs", registry):
        start = num(fields, "start", "start-time")
        duration = num(fields, "duration")
        if start is None or duration is None:
            continue
        hangs.append({"startNs": int(start), "durationNs": int(duration),
                      "type": label(fields, "hang-type", "type") or "Hang"})
    hangs.sort(key=lambda hang: -hang["durationNs"])
    return hangs


def read_hitches(source, registry):
    hitches = []
    for fields in scan(source, "hitches", registry):
        start = num(fields, "start", "start-time")
        duration = num(fields, "duration")
        if start is None or duration is None:
            continue
        hitches.append({"startNs": int(start), "durationNs": int(duration),
                        "process": label(fields, "process"), "narrative": label(fields, "narrative-description")})
    hitches.sort(key=lambda hitch: -hitch["durationNs"])
    return hitches


def read_signposts(source, registry, subsystem=SUBSYSTEM):
    """Pair Begin/End by (category, name, identifier); keep events. Times in ns."""
    open_intervals, intervals, events = {}, [], []
    for fields in scan(source, "os-signpost", registry):
        if label(fields, "subsystem") != subsystem:
            continue
        time = num(fields, "event-time", "time")
        name = label(fields, "signpost-name", "name")
        kind = label(fields, "event-type")
        if time is None or not name:
            continue
        category = label(fields, "category")
        identifier = label(fields, "os-signpost-identifier", "identifier")
        key = (category, name, identifier)
        if kind == "Begin":
            open_intervals.setdefault(key, []).append(int(time))
        elif kind == "End":
            starts = open_intervals.get(key)
            if starts:
                start = starts.pop()
                intervals.append({"name": name, "category": category, "startNs": start, "durationNs": int(time) - start})
        else:
            events.append({"name": name, "category": category, "timeNs": int(time)})
    unclosed = sum(len(starts) for starts in open_intervals.values())
    intervals.sort(key=lambda item: item["startNs"])
    events.sort(key=lambda item: item["timeNs"])
    return intervals, events, unclosed


def signpost_aggregates(intervals):
    grouped = collections.defaultdict(list)
    for interval in intervals:
        grouped[interval["name"]].append(ns_to_ms(interval["durationNs"]))
    result = {}
    for name, values in sorted(grouped.items()):
        result[name] = {"count": len(values), "totalMs": sum(values), "medianMs": statistics.median(values),
                        "p95Ms": percentile(values, 0.95), "maxMs": max(values)}
    return result


class Window:
    """A set of time ranges that share a label; collects main-thread attribution for the samples inside."""
    def __init__(self, label, ranges):
        self.label, self.ranges = label, ranges
        self.main_ns = 0
        self.main_samples = 0
        self.inclusive = collections.Counter()
        self.leaf = collections.Counter()
        self.innermost = collections.Counter()

    def contains(self, time):
        for start, end in self.ranges:
            if start <= time < end:
                return True
        return False


class Profile:
    def __init__(self, registry, app_pattern):
        self.registry = registry
        self.app = re.compile(app_pattern)
        self.app_cache = {}
        self.stack_cache = {}
        self.threads = collections.Counter()      # (process, thread) -> ns
        self.processes = collections.Counter()    # process -> ns
        self.thread_samples = collections.Counter()
        self.per_second = collections.Counter()   # second -> main-thread busy ns
        self.span = [None, None]
        self.run = Window("run", [(0, 1 << 62)])

    def is_app(self, frame_id):
        found = self.app_cache.get(frame_id)
        if found is None:
            interner = self.registry.interner
            name = interner.names[frame_id]
            # Compiler thunks repeat the function they wrap and would double every ranking row.
            found = (not THUNK.match(name)) and (not ENTRY.search(name)) and bool(self.app.search(interner.binaries[frame_id]) or self.app.search(name))
            self.app_cache[frame_id] = found
        return found

    def stack_info(self, stack):
        found = self.stack_cache.get(stack)
        if found is None:
            app_frames = []
            seen = set()
            for frame in stack:
                if frame not in seen and self.is_app(frame):
                    seen.add(frame)
                    app_frames.append(frame)
            # frame 0 is the leaf, so the first app frame is the innermost one.
            found = (tuple(seen), stack[0] if stack else None, app_frames[0] if app_frames else None)
            self.stack_cache[stack] = found
        return found

    def read(self, source, windows, target_pid):
        registry = self.registry
        for fields in scan(source, "time-profile", registry):
            time = num(fields, "sample-time", "time")
            if time is None:
                continue
            weight = num(fields, "weight") or 1_000_000
            thread = fields.get("thread", EMPTY)
            process = fields.get("process", EMPTY)
            thread_process = thread.kids.get("process", process)
            pid = pid_of(process) or pid_of(thread_process)
            process_label = process.label or thread_process.label or ("pid " + str(pid))
            if self.span[0] is None or time < self.span[0]:
                self.span[0] = time
            if self.span[1] is None or time > self.span[1]:
                self.span[1] = time
            self.processes[process_label] += weight
            self.threads[(process_label, thread.label)] += weight
            self.thread_samples[(process_label, thread.label)] += 1
            if target_pid is not None and pid != target_pid:
                continue
            if not MAIN_THREAD.match(thread.label):
                continue
            stack = (fields.get("tagged-backtrace") or fields.get("backtrace") or EMPTY).stack or ()
            apps, leaf, innermost = self.stack_info(stack)
            self.per_second[int(time // 1_000_000_000)] += weight
            for window in (self.run, *[w for w in windows if w.contains(time)]):
                window.main_ns += weight
                window.main_samples += 1
                window.inclusive.update(apps)
                if leaf is not None:
                    window.leaf[leaf] += 1
                if innermost is not None:
                    window.innermost[innermost] += 1

    def name(self, frame_id):
        return self.registry.interner.names[frame_id]

    def rank(self, counter, window, top, sample_ns):
        total = max(1, window.main_samples)
        return [{"symbol": self.name(frame), "samples": count, "ms": count * sample_ns / 1e6,
                 "percentOfMainThread": 100.0 * count / total}
                for frame, count in counter.most_common(top)]

    def summarise(self, window, top):
        sample_ns = window.main_ns / window.main_samples if window.main_samples else 0
        return {"mainThreadMs": ns_to_ms(window.main_ns), "mainThreadSamples": window.main_samples,
                "appInclusive": self.rank(window.inclusive, window, top, sample_ns),
                "appInnermost": self.rank(window.innermost, window, top, sample_ns),
                "leafSelf": self.rank(window.leaf, window, top, sample_ns)}


def read_network(source, registry, toc_schemas, top):
    result = {}
    for schema in toc_schemas:
        if not re.search(r"network|connection|socket|http", schema):
            continue
        rows = 0
        columns = collections.defaultdict(collections.Counter)
        for fields in scan(source, schema, registry):
            rows += 1
            if rows <= 50_000:
                for name, value in fields.items():
                    if value.label and not value.label.lstrip("-").replace(".", "").isdigit():
                        columns[name][value.label] += 1
        result[schema] = {"rows": rows, "topValues": {name: counter.most_common(top)
                                                     for name, counter in columns.items() if len(counter) <= 5000 and name not in ("start", "start-time", "duration")}}
    return result


# ---------------------------------------------------------------- report


def build_report(source, trace_name, top=12, hang_windows=10, app_pattern=DEFAULT_APP_PATTERN):
    warnings = []
    info, schemas, duration = parse_toc(source.toc())
    registry = Registry()

    hangs = read_hitches_safe(read_hangs, source, registry, warnings, "potential-hangs", schemas)
    hitches = read_hitches_safe(read_hitches, source, registry, warnings, "hitches", schemas)
    intervals, events, unclosed = ([], [], 0)
    if not schemas or "os-signpost" in schemas:
        try:
            intervals, events, unclosed = read_signposts(source, registry)
        except TooLarge as error:
            warnings.append("os-signpost: " + str(error))
    if unclosed:
        warnings.append("%d signpost intervals never ended" % unclosed)

    windows = []
    for index, hang in enumerate(hangs[:hang_windows]):
        windows.append(Window("hang %d" % (index + 1), [(hang["startNs"], hang["startNs"] + hang["durationNs"])]))
    by_phase = collections.defaultdict(list)
    for interval in intervals:
        if interval["name"].startswith(PHASE_PREFIX):
            by_phase[interval["name"]].append((interval["startNs"], interval["startNs"] + interval["durationNs"]))
    phase_windows = [Window(name, ranges) for name, ranges in sorted(by_phase.items())]

    profile = Profile(registry, app_pattern)
    try:
        profile.read(source, windows + phase_windows, info["pid"])
    except TooLarge as error:
        warnings.append("time-profile: " + str(error) + " (partial)")
    if profile.span[0] is None:
        warnings.append("no time-profile samples (target pid %s)" % info["pid"])

    run_ms = None
    if profile.span[1] is not None:
        run_ms = ns_to_ms(profile.span[1] - (profile.span[0] or 0))
    elif duration:
        run_ms = duration * 1000

    hang_entries = []
    for index, hang in enumerate(hangs[:top]):
        entry = {"startMs": ns_to_ms(hang["startNs"]), "durationMs": ns_to_ms(hang["durationNs"]), "type": hang["type"]}
        if index < len(windows):
            entry["attribution"] = profile.summarise(windows[index], 8)
        hang_entries.append(entry)
    total_main = ns_to_ms(profile.run.main_ns)
    busy = [{"second": second, "busyMs": ns_to_ms(profile.per_second[second])}
            for second in range(int(profile.span[0] // 1e9) if profile.span[0] is not None else 0,
                                (int(profile.span[1] // 1e9) + 1) if profile.span[1] is not None else 0)]
    threads = [{"process": process, "thread": thread, "cpuMs": ns_to_ms(weight),
                "samples": profile.thread_samples[(process, thread)]}
               for (process, thread), weight in profile.threads.most_common(top * 2)]
    processes = [{"process": process, "cpuMs": ns_to_ms(weight)} for process, weight in profile.processes.most_common(top)]
    phases = {}
    aggregates = signpost_aggregates(intervals)
    for window in phase_windows:
        entry = profile.summarise(window, 6)
        entry["intervals"] = aggregates.get(window.label, {})
        phases[window.label] = entry
    report = {
        "schemaVersion": 1, "trace": trace_name, "target": info, "tablesInTrace": schemas,
        "runMilliseconds": run_ms, "mainThreadCpuMs": total_main,
        "mainThreadBusyPercent": (100.0 * total_main / run_ms) if run_ms else None,
        "hangs": {"count": len(hangs), "totalMs": ns_to_ms(sum(h["durationNs"] for h in hangs)),
                  "maxMs": ns_to_ms(hangs[0]["durationNs"]) if hangs else 0, "top": hang_entries},
        "hitches": {"count": len(hitches), "totalMs": ns_to_ms(sum(h["durationNs"] for h in hitches)),
                    "maxMs": ns_to_ms(hitches[0]["durationNs"]) if hitches else 0,
                    "top": [{"startMs": ns_to_ms(h["startNs"]), "durationMs": ns_to_ms(h["durationNs"]),
                             "process": h["process"]} for h in hitches[:top]]},
        "mainThreadBusyPerSecond": busy,
        "threads": threads, "processes": processes,
        "symbols": profile.summarise(profile.run, top * 2),
        "phases": phases,
        "signposts": {"aggregates": aggregates,
                      "intervals": [dict(i, startMs=ns_to_ms(i["startNs"]), durationMs=ns_to_ms(i["durationNs"])) for i in intervals[:2000]],
                      "events": [dict(e, timeMs=ns_to_ms(e["timeNs"])) for e in events[:2000]],
                      "truncated": len(intervals) > 2000 or len(events) > 2000},
        "network": {}, "warnings": warnings,
    }
    try:
        report["network"] = read_network(source, registry, schemas, 5)
    except TooLarge as error:
        warnings.append("network: " + str(error))
    return report


def read_hitches_safe(reader, source, registry, warnings, schema, schemas):
    if schemas and schema not in schemas:
        return []
    try:
        return reader(source, registry)
    except TooLarge as error:
        warnings.append("%s: %s" % (schema, error))
        return []


def table(headers, rows):
    lines = ["| " + " | ".join(headers) + " |", "|" + "|".join("---" for _ in headers) + "|"]
    lines += ["| " + " | ".join(str(cell) for cell in row) + " |" for row in rows]
    return lines


def top_symbol(hang):
    ranked = hang.get("attribution", {}).get("appInclusive") or []
    return "%s (%.0f%%)" % (ranked[0]["symbol"][:80], ranked[0]["percentOfMainThread"]) if ranked else "-"


def symbol_rows(entries, limit=None):
    return [(entry["symbol"].replace("|", "\\|")[:110], "%.0f" % entry["ms"], "%.1f%%" % entry["percentOfMainThread"])
            for entry in entries[:limit]]


def render_markdown(report):
    target = report["target"]
    lines = ["# Profile: " + report["trace"], "",
             "Target: `%s` pid %s. Run: %s ms; main-thread CPU %.0f ms (%s of the run)." % (
                 target.get("name"), target.get("pid"),
                 "%.0f" % report["runMilliseconds"] if report["runMilliseconds"] else "unknown",
                 report["mainThreadCpuMs"],
                 "%.1f%%" % report["mainThreadBusyPercent"] if report["mainThreadBusyPercent"] is not None else "n/a"), ""]
    for warning in report["warnings"]:
        lines.append("> Warning: " + warning)
    lines += ["", "## Hangs and hitches", "",
              "Hangs: %d, total %.0f ms, max %.0f ms. Hitches: %d, total %.0f ms, max %.0f ms." % (
                  report["hangs"]["count"], report["hangs"]["totalMs"], report["hangs"]["maxMs"],
                  report["hitches"]["count"], report["hitches"]["totalMs"], report["hitches"]["maxMs"]), ""]
    if report["hangs"]["top"]:
        lines += table(["#", "start ms", "duration ms", "type", "top app symbol in the window"],
                       [(i + 1, "%.0f" % h["startMs"], "%.0f" % h["durationMs"], h["type"],
                         top_symbol(h))
                        for i, h in enumerate(report["hangs"]["top"])]) + [""]
    lines += ["## Top app symbols, whole run (main thread)", "", "Inclusive (frames of the app binary on the stack):", ""]
    lines += table(["symbol", "ms", "% of main-thread CPU"], symbol_rows(report["symbols"]["appInclusive"])) + [""]
    lines += ["Innermost app frame (where the app code was when sampled):", ""]
    lines += table(["symbol", "ms", "%"], symbol_rows(report["symbols"]["appInnermost"], 10)) + [""]
    lines += ["Leaf (self) frame, any binary:", ""]
    lines += table(["symbol", "ms", "%"], symbol_rows(report["symbols"]["leafSelf"], 10)) + [""]
    if report["phases"]:
        lines += ["## Phases (ui.profile.* signposts)", ""]
        lines += table(["phase", "count", "total ms", "median ms", "main-thread CPU ms", "top app symbol"],
                       [(name, p["intervals"].get("count", 0), "%.0f" % p["intervals"].get("totalMs", 0),
                         "%.0f" % p["intervals"].get("medianMs", 0), "%.0f" % p["mainThreadMs"],
                         (p["appInclusive"][0]["symbol"][:70] if p["appInclusive"] else "-"))
                        for name, p in report["phases"].items()]) + [""]
    lines += ["## Signpost intervals (BeepBar subsystem)", ""]
    lines += table(["name", "count", "total ms", "median ms", "p95 ms", "max ms"],
                   [(name, a["count"], "%.1f" % a["totalMs"], "%.1f" % a["medianMs"], "%.1f" % a["p95Ms"], "%.1f" % a["maxMs"])
                    for name, a in report["signposts"]["aggregates"].items()]) + [""]
    events = collections.Counter(event["name"] for event in report["signposts"]["events"])
    if events:
        first = {}
        for event in report["signposts"]["events"]:
            first.setdefault(event["name"], event["timeMs"])
        lines += ["Events (count, first at ms):", ""]
        lines += table(["event", "count", "first at ms"], [(name, count, "%.0f" % first[name]) for name, count in sorted(events.items(), key=lambda kv: first[kv[0]])]) + [""]
    lines += ["## CPU per thread", ""]
    lines += table(["process", "thread", "CPU ms", "samples"],
                   [(t["process"], t["thread"][:60], "%.0f" % t["cpuMs"], t["samples"]) for t in report["threads"]]) + [""]
    lines += ["## CPU per process", ""]
    lines += table(["process", "CPU ms"], [(p["process"], "%.0f" % p["cpuMs"]) for p in report["processes"]]) + [""]
    busy = report["mainThreadBusyPerSecond"]
    if busy:
        lines += ["## Main-thread busy per second", "",
                  "max %.0f ms/s, median %.0f ms/s over %d s. Seconds above 500 ms: %s" % (
                      max(b["busyMs"] for b in busy), statistics.median(b["busyMs"] for b in busy), len(busy),
                      ", ".join("%d (%.0f)" % (b["second"], b["busyMs"]) for b in busy if b["busyMs"] > 500) or "none"), ""]
    if report["network"]:
        lines += ["## Network", ""]
        for schema, data in report["network"].items():
            lines.append("- `%s`: %d rows" % (schema, data["rows"]))
        lines.append("")
    else:
        lines += ["## Network", "", "No network table in this trace.", ""]
    return "\n".join(lines) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("trace", type=Path, help=".trace bundle (or a name when --from-xml is used)")
    parser.add_argument("--out", type=Path, help="output prefix; writes <prefix>.json and <prefix>.md (default: next to the trace)")
    parser.add_argument("--top", type=int, default=12, help="rows per ranking (default 12)")
    parser.add_argument("--hang-windows", type=int, default=10, help="hangs that get a per-window symbol attribution (default 10)")
    parser.add_argument("--app-pattern", default=DEFAULT_APP_PATTERN, help="regex for app frames, matched on binary and symbol name")
    parser.add_argument("--max-mib", type=int, default=4096, help="stop reading any single table export after this many MiB (default 4096)")
    parser.add_argument("--from-xml", type=Path, help="read DIR/toc.xml and DIR/<schema>.xml instead of calling xctrace")
    args = parser.parse_args(argv)
    if args.from_xml:
        source = DirectorySource(args.from_xml)
    else:
        if not args.trace.exists():
            parser.error("no such trace: %s" % args.trace)
        source = XctraceSource(args.trace, args.max_mib * 1024 * 1024)
    try:
        report = build_report(source, args.trace.name, args.top, args.hang_windows, args.app_pattern)
    except (RuntimeError, ET.ParseError, OSError) as error:
        print("profile-trace failed: %s" % error, file=sys.stderr)
        return 1
    prefix = args.out or args.trace.with_suffix("")
    prefix.parent.mkdir(parents=True, exist_ok=True)
    Path(str(prefix) + ".json").write_text(json.dumps(report, indent=2) + "\n")
    Path(str(prefix) + ".md").write_text(render_markdown(report))
    print("wrote %s.json and %s.md" % (prefix, prefix))
    return 0


if __name__ == "__main__":
    sys.exit(main())
