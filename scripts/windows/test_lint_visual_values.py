"""Tests for scripts/windows/lint-visual-values.py. Run: python3 -m unittest discover -s scripts/windows"""
import importlib.util, pathlib, tempfile, unittest

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("lint_visual_values", HERE / "lint-visual-values.py")
lint = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lint)

class XamlRules(unittest.TestCase):
    def messages(self, xaml):
        return [m for _, m in lint.lint_xaml(xaml)]

    def test_hex_colours_of_every_length(self):
        for h in ("#FFF", "#FFFF", "#FFFFFF", "#FFFFFFFF"):
            self.assertEqual(len(self.messages('<Border Background="%s"/>' % h)), 1, h)

    def test_theme_resources_and_entities_pass(self):
        xaml = '<Border Background="{ThemeResource BbSurfaceBrush}" CornerRadius="{StaticResource BbRadiusControl}"/>\n<TextBlock Text="a &#x23; b" FontSize="{StaticResource BbTypeBodySize}"/>'
        self.assertEqual(self.messages(xaml), [])

    def test_numeric_font_size_weight_radius(self):
        xaml = '<TextBlock FontSize="14" FontWeight="600"/>\n<Border CornerRadius="4,4,0,0"/>'
        self.assertEqual(sorted(l for l, _ in lint.lint_xaml(xaml)), [1, 1, 2])

    def test_named_weight_is_fine(self):
        self.assertEqual(self.messages('<TextBlock FontWeight="SemiBold"/>'), [])

    def test_setter_value(self):
        xaml = '<Setter Property="FontSize" Value="12"/>\n<Setter Property="Width" Value="12"/>\n<Setter Property="FontSize" Value="{StaticResource X}"/>'
        self.assertEqual([l for l, _ in lint.lint_xaml(xaml)], [1])

    def test_multiline_tag_reports_the_attribute_line(self):
        xaml = '<TextBlock\n    Text="x"\n    FontSize="13"/>'
        self.assertEqual([l for l, _ in lint.lint_xaml(xaml)], [3])

    def test_comments_are_ignored(self):
        self.assertEqual(self.messages('<!-- #FF0000 FontSize="9" -->\n<Grid/>'), [])

class CSharpRules(unittest.TestCase):
    def lines(self, cs):
        return [l for l, _ in lint.lint_cs(cs)]

    def test_each_rule(self):
        cs = "\n".join([
            "var a = Color.FromArgb(255, 1, 2, 3);",          # 1
            "var b = Colors.Red;",                              # 2
            'var c = "#FF112233";',                             # 3
            "t.FontSize = 14;",                                 # 4
            "t.FontWeight = new FontWeight(600);",              # 5
            "b.CornerRadius = new CornerRadius(4);",            # 6
            "b.CornerRadius = new(8);",                         # 7
            "var d = Windows.UI.ColorHelper.FromArgb(1,2,3,4);",  # 8
        ])
        self.assertEqual(self.lines(cs), [1, 2, 3, 4, 5, 6, 7, 8])

    def test_resources_comments_and_transparent_pass(self):
        cs = "\n".join([
            "t.FontSize = (double)Application.Current.Resources[\"BbTypeBodySize\"];",
            "b.Background = new SolidColorBrush(Colors.Transparent);",
            "// Color.FromArgb(1,2,3,4)",
            "/* t.FontSize = 14; */",
            'var s = "// not a comment #FFF";' ,
        ])
        # the last line is a string literal with a hex colour inside: flagged only when the whole string is a colour
        self.assertEqual(self.lines(cs), [])

class Scan(unittest.TestCase):
    def make(self, files):
        tmp = tempfile.TemporaryDirectory(); self.addCleanup(tmp.cleanup)
        root = pathlib.Path(tmp.name)
        for rel, text in files.items():
            p = root / rel; p.parent.mkdir(parents=True, exist_ok=True); p.write_text(text, encoding="utf-8")
        return root

    def test_missing_app_folder_passes(self):
        root = self.make({"README": "x"})
        self.assertEqual(lint.main(["--root", str(root)]), 0)

    def test_theme_folder_and_build_output_are_skipped(self):
        root = self.make({
            "windows/app/BeepBar.App/Theme/Tokens.xaml": '<Color>#FF000000</Color>',
            "windows/app/BeepBar.App/obj/x.cs": "var c = Colors.Red;",
            "windows/app/BeepBar.App/Views/Home.xaml": '<Grid Background="#FFFFFF"/>',
        })
        v, _ = lint.scan(root, [])
        self.assertEqual([(r, l) for r, l, _ in v], [("windows/app/BeepBar.App/Views/Home.xaml", 1)])
        self.assertEqual(lint.main(["--root", str(root)]), 1)

    def test_allowlist_line_and_file(self):
        root = self.make({
            "windows/app/A.xaml": '<Grid Background="#FFFFFF"/>\n<Grid Background="#000000"/>',
            "windows/app/B.cs": "var c = Colors.Red;",
            "scripts/windows/lint-visual-values-allow.txt": "windows/app/A.xaml:1  # screenshot backdrop\nwindows/app/B.cs  # interop sample\nwindows/app/Gone.cs  # stale\n",
        })
        allow = lint.load_allow(root / "scripts/windows/lint-visual-values-allow.txt")
        v, used = lint.scan(root, allow)
        self.assertEqual([(r, l) for r, l, _ in v], [("windows/app/A.xaml", 2)])
        self.assertEqual(used, {0, 1})

    def test_allowlist_needs_a_reason(self):
        root = self.make({"scripts/windows/lint-visual-values-allow.txt": "windows/app/A.xaml:1\n"})
        with self.assertRaises(ValueError):
            lint.load_allow(root / "scripts/windows/lint-visual-values-allow.txt")

if __name__ == "__main__":
    unittest.main()
