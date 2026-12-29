#!/usr/bin/env python3
import importlib.util
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location('check_docs', Path(__file__).with_name('check-docs.py'))
check_docs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_docs)


class CheckDocsTests(unittest.TestCase):
    def check(self, files):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name, text in files.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(text, encoding='utf-8')
            errors, graph = check_docs.check_links(root, set(files))
            return errors + check_docs.check_reachable(set(files), graph)

    def test_valid_links_anchors_folders_and_code(self):
        self.assertEqual(self.check({
            'docs/README.md': '[a](a.md#the-part-1) [s](sub) [w](https://example.com) `[x](no.md)`\n```\n[y](no.md)\n```\n',
            'docs/a.md': '## The part\n## The part\n',
            'docs/sub/README.md': '[up](../a.md)\n',
        }), [])

    def test_broken_link_missing_anchor_and_orphan(self):
        errors = self.check({
            'docs/README.md': '[a](a.md#nope) [b](gone.md)\n',
            'docs/a.md': '# A\n',
            'docs/orphan.md': '# O\n',
        })
        self.assertEqual(len(errors), 3, errors)


if __name__ == '__main__':
    unittest.main()
