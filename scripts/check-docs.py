#!/usr/bin/env python3
"""Documentation checks, run by CI on every pull request (docs/README.md).

1. Relative links and anchors in tracked Markdown files exist.
2. Every Markdown file under docs/ is reachable from docs/README.md.
3. The privacy notice: the bundled copy equals the published one and passes the content rules of
   PrivacyNoticeTests. A text-only pull request skips the Swift tests, so they run here too.
"""
import os
import re
import subprocess
import sys
import urllib.parse
from pathlib import Path

LINK = re.compile(r'\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)|<(?:a|img|source)\b[^>]*?\b(?:href|src|srcset)="([^"]+)"')


def prose(text):
    """The text without fenced blocks and inline code, where brackets are not links."""
    text = re.sub(r'^ *(```|~~~).*?^ *\1[^\n]*$', '', text, flags=re.S | re.M)
    return re.sub(r'`[^`\n]*`', '``', text)


def anchors(text):
    """The heading anchors GitHub generates, plus explicit id/name attributes."""
    found, seen = set(re.findall(r'<a\s+(?:id|name)="([^"]+)"', text)), {}
    for heading in re.findall(r'^#{1,6}\s+(.+?)\s*#*\s*$', re.sub(r'^ *```.*?^ *```', '', text, flags=re.S | re.M), flags=re.M):
        heading = re.sub(r'\[([^\]]*)\]\([^)]*\)', r'\1', heading)
        slug = re.sub(r'[^\w\- ]', '', heading.lower()).replace(' ', '-')
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        found.add(f'{slug}-{count}' if count else slug)
    return found


def check_links(root, tracked):
    errors, graph = [], {}
    for name in (path for path in tracked if path.endswith('.md')):
        graph[name] = set()
        for match in LINK.finditer(prose((root / name).read_text(encoding='utf-8'))):
            link = match.group(1) or match.group(2)
            if re.match(r'[a-z][a-z0-9+.-]*:', link, re.I):
                continue
            path, _, anchor = link.partition('#')
            path = urllib.parse.unquote(path)
            target = os.path.normpath(os.path.join(os.path.dirname(name), path)).replace(os.sep, '/') if path else name
            if target not in tracked and not any(t.startswith(target + '/') for t in tracked):
                errors.append(f'{name}: broken link {link}')
                continue
            if target not in tracked:
                target = f'{target}/README.md'
            if target in tracked and target.endswith('.md'):
                graph[name].add(target)
                if anchor and anchor not in anchors((root / target).read_text(encoding='utf-8')):
                    errors.append(f'{name}: missing anchor {link}')
    return errors, graph


def check_reachable(tracked, graph, index='docs/README.md'):
    seen, queue = set(), [index]
    while queue:
        name = queue.pop()
        if name not in seen:
            seen.add(name)
            queue.extend(graph.get(name, ()))
    return [f'{name}: not reachable from {index}' for name in sorted(tracked)
            if name.startswith('docs/') and name.endswith('.md') and name not in seen]


def check_privacy(root):
    published = (root / 'docs/privacy-notice.md').read_text(encoding='utf-8')
    if (root / 'Sources/BeepbarApp/Resources/privacy-notice.md').read_text(encoding='utf-8') != published:
        return ['privacy notice: the bundled copy differs from docs/privacy-notice.md']
    italian, _, rest = published.partition('## Italiano\n')[2].partition('## English\n')
    english, marker, references = rest.partition('Provider documentation / documentazione del fornitore:')
    if not (italian and english and marker):
        return ['privacy notice: missing language section or provider references']
    texts = {'italian': italian + marker + references, 'english': english + marker + references}
    tests = (root / 'Tests/BeepbarAppTests/Account/PrivacyNoticeTests.swift').read_text(encoding='utf-8')
    body = tests[tests.index('func bundledNoticeMatchesReviewedDocumentAndBothLanguages'):]
    rule = re.compile(r'#expect\((!?)(italian|english|text)\.(contains|localizedCaseInsensitiveContains)\("([^"\\]*)"\)\)')
    rules = rule.findall(body)
    if not rules or len(rules) != len(re.findall(r'ontains\(', body)):
        return ['privacy notice: PrivacyNoticeTests has a rule this script cannot read']
    errors = []
    for negated, subject, method, value in rules:
        for language in texts if subject == 'text' else [subject]:
            text = texts[language]
            found = value.lower() in text.lower() if method != 'contains' else value in text
            if found == bool(negated):
                errors.append(f'privacy notice ({language}): {"must not contain" if negated else "must contain"} "{value}"')
    return errors


def main():
    root = Path(__file__).resolve().parent.parent
    listing = subprocess.check_output(['git', '-C', str(root), 'ls-files', '-z']).decode()
    tracked = {name for name in listing.split('\0') if name and (root / name).exists()}
    errors, graph = check_links(root, tracked)
    errors += check_reachable(tracked, graph) + check_privacy(root)
    for error in errors:
        print(error, file=sys.stderr)
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
