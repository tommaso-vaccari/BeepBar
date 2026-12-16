#!/usr/bin/env python3
"""Offline tests for profile-trace.py on a tiny synthetic xctrace XML export. No Instruments, app or network."""
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("profile_trace", Path(__file__).with_name("profile-trace.py"))
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)

TOC = """<trace-toc><run number="1"><info><target><process name="Beepbar" pid="7" return-exit-status="0"/></target></info>
<data><table schema="time-profile"/><table schema="potential-hangs"/><table schema="os-signpost"/>
<table schema="hitches"/><table schema="network-connection-detected"/><table schema="swiftui-updates"/></data></run></trace-toc>"""

HANGS = """<trace-query-result><node><schema name="potential-hangs"/>
<row><start id="1">1900000000</start><duration id="2">500000000</duration><hang-type fmt="Hang">h</hang-type></row>
<row><start>9000000000</start><duration>150000000</duration><hang-type fmt="Microhang">m</hang-type></row>
</node></trace-query-result>"""

HITCHES = """<trace-query-result><node><schema name="hitches"/>
<row><start-time>2000000000</start-time><duration>33000000</duration><process fmt="Beepbar (7)"><pid>7</pid></process></row>
</node></trace-query-result>"""

def signpost(time, kind, name, identifier, subsystem="io.github.tvaccari.beepbar.performance"):
    return ('<row><event-time>%d</event-time><subsystem>%s</subsystem><category>ui</category>'
            '<signpost-name>%s</signpost-name><event-type>%s</event-type>'
            '<os-signpost-identifier>%s</os-signpost-identifier></row>' % (time, subsystem, name, kind, identifier))

SIGNPOSTS = ("<trace-query-result><node><schema name=\"os-signpost\"/>" +
             signpost(2_000_000_000, "Begin", "ui.profile.navigateHome", "0x1") +
             signpost(2_100_000_000, "End", "ui.profile.navigateHome", "0x1") +
             signpost(3_000_000_000, "Begin", "ui.profile.navigateHome", "0x2") +
             signpost(3_300_000_000, "End", "ui.profile.navigateHome", "0x2") +
             signpost(500, "Event", "ui.iconReady", "0x3") +
             signpost(600, "Begin", "courses.refresh", "0x4") +   # never ends
             signpost(700, "Event", "Foreign", "0x5", subsystem="com.apple.other") +
             "</node></trace-query-result>")

# Row 2 reuses every element of row 1 through ref=, like a real export does.
PROFILE = """<trace-query-result><node><schema name="time-profile"/>
<row><sample-time>2000000000</sample-time>
 <thread id="2" fmt="Main Thread 0x1 (Beepbar, pid: 7)"><process id="3" fmt="Beepbar (7)"><pid>7</pid></process></thread>
 <process ref="3"/><weight id="4" fmt="1.00 ms">1000000</weight>
 <tagged-backtrace id="5"><backtrace id="6">
  <frame id="7" name="swift_retain"><binary id="8" name="libswiftCore.dylib"/></frame>
  <frame id="9" name="HomeContent.fileMenu"><binary id="10" name="Beepbar"/></frame>
  <frame id="11" name="partial apply for HomeContent.fileMenu"><binary ref="10"/></frame>
  <frame id="12" name="HomeModel.build()"><binary ref="10"/></frame>
  <frame id="18" name="main"><binary ref="10"/></frame>
 </backtrace></tagged-backtrace></row>
<row><sample-time>2001000000</sample-time><thread ref="2"/><process ref="3"/><weight ref="4"/><tagged-backtrace ref="5"/></row>
<row><sample-time>2002000000</sample-time><thread ref="2"/><process ref="3"/><weight ref="4"/>
 <tagged-backtrace id="13"><backtrace id="14"><frame ref="12"/></backtrace></tagged-backtrace></row>
<row><sample-time>2500000000</sample-time><thread id="15" fmt="Worker 0x2 (Beepbar, pid: 7)"><process ref="3"/></thread>
 <process ref="3"/><weight ref="4"/><tagged-backtrace ref="5"/></row>
<row><sample-time>2600000000</sample-time>
 <thread id="16" fmt="Main Thread 0x9 (WebContent, pid: 9)"><process id="17" fmt="WebContent (9)"><pid>9</pid></process></thread>
 <process ref="17"/><weight ref="4"/><tagged-backtrace ref="5"/></row>
<row><sample-time>8000000000</sample-time><thread ref="2"/><process ref="3"/><weight ref="4"/><tagged-backtrace ref="13"/></row>
</node></trace-query-result>"""

NETWORK = """<trace-query-result><node><schema name="network-connection-detected"/>
<row><start-time>1</start-time><remote-address fmt="10.0.0.1:443">a</remote-address></row>
<row><start-time>2</start-time><remote-address fmt="10.0.0.1:443">a</remote-address></row>
</node></trace-query-result>"""


def write_fixture(directory):
    for name, content in (("toc", TOC), ("potential-hangs", HANGS), ("hitches", HITCHES),
                          ("os-signpost", SIGNPOSTS), ("time-profile", PROFILE),
                          ("network-connection-detected", NETWORK)):
        (Path(directory) / (name + ".xml")).write_text(content)


class ProfileTraceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        write_fixture(self.temporary.name)
        self.addCleanup(self.temporary.cleanup)
        self.report = tool.build_report(tool.DirectorySource(self.temporary.name), "fixture.trace")

    def test_target_and_run_totals(self):
        report = self.report
        self.assertEqual((report["target"]["name"], report["target"]["pid"]), ("Beepbar", "7"))
        # Four Beepbar samples are on the main thread of pid 7: 3 early, 1 at 8 s. The Worker and
        # WebContent samples must not count towards the main thread.
        self.assertEqual(report["mainThreadCpuMs"], 4.0)
        self.assertEqual({p["process"] for p in report["processes"]}, {"Beepbar (7)", "WebContent (9)"})
        busy = {b["second"]: b["busyMs"] for b in report["mainThreadBusyPerSecond"]}
        self.assertEqual((busy[2], busy[5], busy[8]), (3.0, 0.0, 1.0))

    def test_per_thread_cpu(self):
        beepbar_main = [t for t in self.report["threads"] if "pid: 7" in t["thread"] and t["thread"].startswith("Main")][0]
        self.assertEqual(beepbar_main["cpuMs"], 4.0)
        self.assertEqual([t for t in self.report["threads"] if t["thread"].startswith("Worker")][0]["cpuMs"], 1.0)

    def test_symbols_inclusive_innermost_and_thunks_ignored(self):
        symbols = self.report["symbols"]
        inclusive = {row["symbol"]: row["samples"] for row in symbols["appInclusive"]}
        self.assertEqual(inclusive["HomeContent.fileMenu"], 2)
        self.assertEqual(inclusive["HomeModel.build()"], 4)
        self.assertNotIn("main", inclusive)   # entry-point frames are not ranked
        self.assertNotIn("partial apply for HomeContent.fileMenu", inclusive)
        self.assertNotIn("swift_retain", inclusive)   # not an app binary
        innermost = {row["symbol"]: row["samples"] for row in symbols["appInnermost"]}
        self.assertEqual(innermost, {"HomeContent.fileMenu": 2, "HomeModel.build()": 2})
        leaf = {row["symbol"]: row["samples"] for row in symbols["leafSelf"]}
        self.assertEqual(leaf, {"swift_retain": 2, "HomeModel.build()": 2})
        self.assertEqual(symbols["appInclusive"][0]["percentOfMainThread"], 100.0)

    def test_hang_windows_attribute_only_their_samples(self):
        hangs = self.report["hangs"]
        self.assertEqual((hangs["count"], hangs["totalMs"], hangs["maxMs"]), (2, 650.0, 500.0))
        first = hangs["top"][0]
        self.assertEqual((first["type"], first["durationMs"]), ("Hang", 500.0))
        # 1.9 s to 2.4 s holds the three early main-thread samples.
        attribution = first["attribution"]
        self.assertEqual(attribution["mainThreadSamples"], 3)
        self.assertEqual(attribution["appInclusive"][0]["symbol"], "HomeModel.build()")
        self.assertEqual(hangs["top"][1]["attribution"]["mainThreadSamples"], 0)

    def test_hitches(self):
        self.assertEqual((self.report["hitches"]["count"], self.report["hitches"]["totalMs"]), (1, 33.0))

    def test_signpost_pairing_aggregates_and_phase_attribution(self):
        signposts = self.report["signposts"]
        aggregate = signposts["aggregates"]["ui.profile.navigateHome"]
        self.assertEqual(aggregate["count"], 2)
        self.assertEqual(round(aggregate["totalMs"]), 400)
        self.assertEqual(round(aggregate["medianMs"]), 200)
        self.assertEqual(round(aggregate["maxMs"]), 300)
        self.assertNotIn("courses.refresh", signposts["aggregates"])   # never ended
        self.assertTrue(any("never ended" in warning for warning in self.report["warnings"]))
        self.assertEqual([e["name"] for e in signposts["events"]], ["ui.iconReady"])   # foreign subsystem dropped
        phase = self.report["phases"]["ui.profile.navigateHome"]
        self.assertEqual(phase["mainThreadSamples"], 3)   # 2.0-2.1 s window
        self.assertEqual(phase["intervals"]["count"], 2)

    def test_network_summary(self):
        network = self.report["network"]["network-connection-detected"]
        self.assertEqual(network["rows"], 2)
        self.assertEqual(network["topValues"]["remote-address"], [("10.0.0.1:443", 2)])

    def test_markdown_and_json_render(self):
        markdown = tool.render_markdown(self.report)
        for expected in ("## Hangs and hitches", "HomeContent.fileMenu", "ui.profile.navigateHome", "## Network"):
            self.assertIn(expected, markdown)
        json.dumps(self.report)

    def test_swiftui_updates_is_never_exported(self):
        with self.assertRaises(ValueError):
            tool.DirectorySource(self.temporary.name).open("swiftui-updates")
        with self.assertRaises(ValueError):
            tool.XctraceSource("x.trace", 1).open("swiftui-updates")

    def test_missing_tables_are_not_fatal(self):
        (Path(self.temporary.name) / "potential-hangs.xml").unlink()
        report = tool.build_report(tool.DirectorySource(self.temporary.name), "fixture.trace")
        self.assertEqual(report["hangs"]["count"], 0)

    def test_capped_reader_stops_runaway_export(self):
        reader = tool.CappedReader(io.BytesIO(b"x" * 100), 10)
        with self.assertRaises(tool.TooLarge):
            reader.read(50)

    def test_cli_writes_both_files(self):
        out = Path(self.temporary.name) / "result"
        self.assertEqual(tool.main(["fixture.trace", "--from-xml", self.temporary.name, "--out", str(out)]), 0)
        self.assertEqual(json.loads(Path(str(out) + ".json").read_text())["target"]["pid"], "7")
        self.assertIn("# Profile", Path(str(out) + ".md").read_text())


if __name__ == "__main__":
    unittest.main()
