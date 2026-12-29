"""Tests for scripts/windows/string-parity.py. Run: python3 -m unittest discover -s scripts/windows"""
import contextlib, importlib.util, io, pathlib, re, tempfile, unittest
import xml.etree.ElementTree as ET

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("string_parity", HERE / "string-parity.py")
sp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sp)

SWIFT = r'''
import Foundation
// tr("Commento", "Comment") must be ignored
/* tr("Blocco", "Block") */
let a = tr("Impostazioni", "Settings")
let b = BilingualText("Apri nel browser", "Open in browser")
let c = tr("Ciao \(user.name), hai \(count) file", "\(count) files for \(user.name)?")
let d = tr("Riga uno\n\"citata\"", "Line one\n\"quoted\"")
let e = tr("Parte uno, " + "parte due", "Part one, " + "part two")
let f = tr("\(model.total) file", englishCount(model.total, "file", "files"))
let g = BilingualText(italianCount(n, "registrazione", "registrazioni"), englishCount(n, "recording", "recordings"))
let h = tr(names.italian, names.english)
let i = tr("Totale \(Int(x.rounded()))%", "Total \(Int(x.rounded()))%")
let j = tr("Solo italiano \(a)", "English only \(b)")
let k = tr("Fuori \(tr("dentro", "inside"))", "Out \(tr("dentro", "inside"))")
let l = viewModel.tr("Metodo", "Method")
func tr(_ italian: String, _ english: String) -> String { italian }
let m = tr("Graffe {x}", "Braces {x}")
let n = tr("Con graffe \(a) {x}", "With braces \(a) {x}")
let o = tr("""
    Prima riga
      indentata
    """, "Multi")
let p = tr("Apostrofo d\u{2019}ateneo", "University\u{2019}s")
'''

class Extraction(unittest.TestCase):
    def setUp(self):
        self.calls = sp.scan_swift_source(SWIFT, "X.swift")
        self.entries, self.skipped = {}, []
        for c in self.calls:
            e, why = sp.classify(c)
            (self.entries.__setitem__(e.it[next(iter(e.it))], e) if e else self.skipped.append((c, why)))

    def by_it(self, text):
        return self.entries[text]

    def test_comments_methods_and_definition_are_not_calls(self):
        snippets = [c.snippet for c in self.calls]
        self.assertFalse(any("Commento" in s or "Blocco" in s or "Metodo" in s for s in snippets))
        self.assertFalse(any(s.startswith("tr(_") for s in snippets))

    def test_plain_pair_and_bilingual_text(self):
        self.assertEqual(self.by_it("Impostazioni").en[""], "Settings")
        self.assertEqual(self.by_it("Apri nel browser").en[""], "Open in browser")

    def test_placeholders_follow_the_italian_order_in_both_languages(self):
        e = self.by_it("Ciao {0}, hai {1} file")
        self.assertEqual(e.en[""], "{1} files for {0}?")
        self.assertEqual(e.exprs, ["user.name", "count"])

    def test_escapes_unicode_and_concatenation(self):
        self.assertEqual(self.by_it('Riga uno\n"citata"').en[""], 'Line one\n"quoted"')
        self.assertEqual(self.by_it("Parte uno, parte due").en[""], "Part one, part two")
        self.assertEqual(self.by_it("Apostrofo d’ateneo").en[""], "University’s")

    def test_multiline_string_is_dedented(self):
        self.assertEqual(self.by_it("Prima riga\n  indentata").en[""], "Multi")

    def test_plurals(self):
        e = self.by_it("{0} file")  # it_one == it_many for an invariable Italian noun
        self.assertEqual(e.kind, "plural")
        self.assertEqual(e.en, {"_one": "{0} file", "_other": "{0} files"})
        g = next(x for x in self.entries.values() if x.it.get("_one") == "{0} registrazione")
        self.assertEqual((g.it["_other"], g.en["_one"], g.en["_other"]), ("{0} registrazioni", "{0} recording", "{0} recordings"))

    def test_braces_are_doubled_only_with_placeholders(self):
        self.assertEqual(self.by_it("Graffe {x}").it[""], "Graffe {x}")
        self.assertEqual(self.by_it("Con graffe {0} {{x}}").en[""], "With braces {0} {{x}}")

    def test_skipped_with_reasons_and_lines(self):
        why = {c.snippet: w for c, w in self.skipped}
        self.assertTrue(any("not a string literal" in w for s, w in why.items() if "names.italian" in s))
        self.assertTrue(any("complex interpolation" in w for s, w in why.items() if "Int(x.rounded())" in s))
        self.assertTrue(any("only in English" in w or "different interpolations" in w for s, w in why.items() if "Solo italiano" in s))
        lines = {c.line for c, _ in self.skipped}
        self.assertIn(SWIFT.split("\n").index('let h = tr(names.italian, names.english)') + 1, lines)

    def test_nested_call_inside_interpolation_is_found_but_outer_is_skipped(self):
        self.assertIn("dentro", self.entries)
        self.assertTrue(any("Fuori" in c.snippet for c, _ in self.skipped))

class Keys(unittest.TestCase):
    def test_slug_and_stability(self):
        k = sp.make_key("Impostazioni", "Settings & more")
        self.assertRegex(k, r"^settings_more_[0-9a-f]{6}$")
        self.assertEqual(k, sp.make_key("Impostazioni", "Settings & more"))
        self.assertNotEqual(k, sp.make_key("Altro", "Settings & more"))
        self.assertNotIn(".", k)

    def test_placeholders_do_not_leak_into_the_slug(self):
        self.assertTrue(sp.make_key("{0} file", "{0} files").startswith("files_"))

class Fixture(unittest.TestCase):
    def make(self, swift, boards=None, extra=None):
        tmp = tempfile.TemporaryDirectory(); self.addCleanup(tmp.cleanup)
        root = pathlib.Path(tmp.name)
        files = {"Sources/BeepbarApp/A.swift": swift, **(extra or {})}
        for name, text in (boards or {}).items(): files["docs/new-ui/design/%s.dc.html" % name] = text
        for rel, text in files.items():
            p = root / rel; p.parent.mkdir(parents=True, exist_ok=True); p.write_text(text, encoding="utf-8")
        return root

    def run_main(self, root, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = sp.main(["--root", str(root), *args])
        return rc, out.getvalue(), err.getvalue()

class Generation(Fixture):
    def test_resw_are_valid_and_parallel(self):
        root = self.make('let a = tr("Più \\"qui\\" & <là>", "More \\"here\\" & <there>")\nlet b = tr("{0}", "x")\n'.replace("{0}", "Uno"))
        rc, _, _ = self.run_main(root)
        self.assertEqual(rc, 0)
        data = {}
        for lang in ("it-IT", "en-US"):
            tree = ET.parse(root / "windows/app/BeepBar.App/Strings" / lang / "Resources.resw")
            data[lang] = {d.get("name"): d.findtext("value") for d in tree.getroot().iter("data")}
        self.assertEqual(sorted(data["it-IT"]), sorted(data["en-US"]))
        key = next(k for k in data["en-US"] if k.startswith("more_here_there"))
        self.assertEqual(data["it-IT"][key], 'Più "qui" & <là>')
        self.assertEqual(data["en-US"][key], 'More "here" & <there>')

    def test_unrelated_string_does_not_rename_keys_and_output_is_deterministic(self):
        one = 'let a = tr("Uno", "One")\n'
        two = one + 'let b = tr("Due", "Two")\nlet c = tr("Uno", "One")\n'
        r1, r2 = self.make(one), self.make(two)
        self.run_main(r1); self.run_main(r2)
        names = lambda r: {d.get("name") for d in ET.parse(r / "windows/app/BeepBar.App/Strings/en-US/Resources.resw").getroot().iter("data")}
        self.assertTrue(names(r1) < names(r2))     # the old key is still there, the duplicate pair is one key
        self.assertEqual(len(names(r2)), 2)
        before = (r2 / "windows/app/BeepBar.App/Strings/en-US/Resources.resw").read_text(encoding="utf-8")
        self.run_main(r2)
        self.assertEqual(before, (r2 / "windows/app/BeepBar.App/Strings/en-US/Resources.resw").read_text(encoding="utf-8"))

    def test_windows_only_strings_are_merged_and_reported(self):
        root = self.make('let a = tr("Uno", "One")\n', extra={"windows/app/BeepBar.App/Strings/windows-only.json": '{"Tray_Quit": {"it": "Esci", "en": "Exit", "comment": "tray menu"}}'})
        self.run_main(root, "--report", str(root / "r.md"))
        en = ET.parse(root / "windows/app/BeepBar.App/Strings/en-US/Resources.resw").getroot()
        self.assertEqual({d.get("name"): d.findtext("value") for d in en.iter("data")}["Tray_Quit"], "Exit")
        self.assertIn("Tray_Quit", (root / "r.md").read_text(encoding="utf-8"))

class Check(Fixture):
    def test_check_flow(self):
        root = self.make('let a = tr("Uno", "One")\n')
        rc, _, err = self.run_main(root, "--check")
        self.assertEqual(rc, 1); self.assertIn("stale", err)           # not generated yet
        self.run_main(root)
        self.assertEqual(self.run_main(root, "--check")[0], 0)
        (root / "Sources/BeepbarApp/A.swift").write_text('let a = tr("Uno", "One")\nlet b = tr("Due", "Two")\n', encoding="utf-8")
        self.assertEqual(self.run_main(root, "--check")[0], 1)         # a new Mac string: regenerate
        self.run_main(root)
        self.assertEqual(self.run_main(root, "--check")[0], 0)

    def test_new_skipped_pair_fails_until_the_baseline_is_updated(self):
        root = self.make('let a = tr("Uno", "One")\n')
        self.run_main(root, "--update-baseline")
        self.assertEqual(self.run_main(root, "--check")[0], 0)
        (root / "Sources/BeepbarApp/A.swift").write_text('let a = tr("Uno", "One")\nlet b = tr(x, y)\n', encoding="utf-8")
        rc, _, err = self.run_main(root, "--check")
        self.assertEqual(rc, 1); self.assertIn("new mismatch: skipped Sources/BeepbarApp/A.swift", err)
        self.run_main(root, "--update-baseline")
        self.assertEqual(self.run_main(root, "--check")[0], 0)

    def test_a_key_used_in_the_app_must_exist(self):
        root = self.make('let a = tr("Uno", "One")\nlet b = tr("\\(n) file", englishCount(n, "file", "files"))\n')
        self.run_main(root)
        resw = (root / "windows/app/BeepBar.App/Strings/en-US/Resources.resw").read_text(encoding="utf-8")
        keys = [k for k in re.findall(r'data name="([^"]+)"', resw)]
        app = root / "windows/app/BeepBar.App/Page.cs"
        app.write_text("".join('S("%s");\n' % k for k in keys), encoding="utf-8")
        self.assertEqual(self.run_main(root, "--check")[0], 0)
        app.write_text('S("uno_000000");', encoding="utf-8")
        rc, _, err = self.run_main(root, "--check")
        self.assertEqual(rc, 1); self.assertIn("unknown key: uno_000000 (windows/app/BeepBar.App/Page.cs)", err)

    def test_a_check_without_the_boards_says_so(self):
        root = self.make('let a = tr("Uno", "One")\n')
        self.run_main(root)
        self.assertIn("mockup texts not checked", self.run_main(root, "--check")[1])

class Mockup(Fixture):
    BOARD = ('<html><head><title>T</title><style>.a{content:"Nascosto"}</style></head><body>'
             '<script>var s = "Nel codice";</script>'
             '<button aria-label="Riduci a icona" title="{{tip}}">Impostazioni</button>'
             '<span>12 file nuovi</span><span>Solo Windows {{x}}</span><span>10:43</span><span>Ciao   {{name}}, hai 3 file</span>'
             '</body></html>')

    def test_mockup_only_texts(self):
        root = self.make('let a = tr("Impostazioni", "Settings")\nlet b = tr("\\(n) file nuovi", "\\(n) new files")\n'
                         'let c = tr("Ciao \\(who), hai \\(count) file", "Hi")\n'.replace('"Hi")', '"Hi \\(who) \\(count)")'),
                         boards={"WinTest": self.BOARD, "Other": "<p>Ignorato</p>"})
        entries, wo, skipped, per_dir, mock, only = sp.analyse(sp.Config(root))
        shown = sorted(v[0] for v in only.values())
        self.assertEqual(shown, ["Riduci a icona", "Solo Windows {{x}}"])
        self.assertNotIn(sp.norm("Nascosto"), mock)       # style content is not text
        self.assertNotIn(sp.norm("Nel codice"), mock)     # script content is not text
        self.assertNotIn(sp.norm("10:43"), mock)          # no letters
        self.assertEqual(mock[sp.norm("Riduci a icona")][1], ["WinTest"])

    def test_updating_the_baseline_without_the_boards_keeps_their_texts(self):
        root = self.make('let a = tr("Uno", "One")\n', boards={"WinTest": self.BOARD})
        self.run_main(root, "--update-baseline")
        for board in root.rglob("WinTest*"): board.unlink()   # the boards live on the design branch
        (root / "Sources/BeepbarApp/A.swift").write_text('let b = tr(x, y)\n', encoding="utf-8")
        self.run_main(root, "--update-baseline")
        lines = (root / sp.Config(root).baseline).read_text(encoding="utf-8").splitlines()
        self.assertIn("mockup Riduci a icona", lines)
        self.assertEqual(len([l for l in lines if l.startswith("skipped ")]), 1)

    def test_report_sections(self):
        root = self.make('let a = tr("Impostazioni", "Settings")\nlet b = tr(x, y)\n', boards={"WinTest": self.BOARD})
        text = sp.report(*sp.analyse(sp.Config(root)))
        self.assertIn("## Mac strings not in the .resw (1)", text)
        self.assertIn("A.swift:2", text)
        self.assertIn("- Riduci a icona", text)
        self.assertIn("## Windows-only strings (0)", text)

class Real(unittest.TestCase):
    def test_committed_resw_are_valid_xml_with_equal_keys(self):
        base = HERE.parents[1] / "windows/app/BeepBar.App/Strings"
        if not (base / "it-IT/Resources.resw").exists(): self.skipTest("Strings/ not generated")
        keys = []
        for lang in ("it-IT", "en-US"):
            root = ET.parse(base / lang / "Resources.resw").getroot()
            names = [d.get("name") for d in root.iter("data")]
            self.assertEqual(len(names), len(set(names)))
            keys.append(names)
        self.assertEqual(keys[0], keys[1])

if __name__ == "__main__":
    unittest.main()
