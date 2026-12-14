#!/usr/bin/env python3
"""Local archive fixture for recordings-benchmark; no external network or user data."""
import argparse
import http.server
import json
import subprocess
import threading
import urllib.parse

class Server(http.server.ThreadingHTTPServer):
    requests = 0

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        self.server.requests += 1
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        code = q.get('contesto', ['000001'])[0]
        page = int(q.get('page', ['1'])[0])
        pages = int(q.get('pages', ['2'])[0])
        row = ("<tr><td><a href='https://onlineservices.polimi.it/recman_frontend/recman_frontend/controller/ArchivioListActivity.do?evn_preview_link=evento&amp;transfer_id="
               + code + str(page) + "'>Play</a></td><td>2026 / 27</td><td>30/09/2026 12:29</td><td>"
               + code + " - SYNTHETIC (TEACHER)</td><td>Lezione</td><td>Lesson</td><td></td><td>97 min</td><td>179 MB</td></tr>")
        nxt = f"<a href='/?contesto={code}&amp;page={page+1}&amp;pages={pages}'>prossima</a>" if page < pages else ''
        body = (f"<html><body><form action='/'><select name='aa'><option value='2026'>2026 / 27</option></select>"
                f"<input name='contesto' value='{code}'><input type='hidden' name='pages' value='{pages}'>"
                f"<input type='submit' name='EVN_SEARCH' value='Cerca'></form><table>{row}</table>"
                f"<p>pag. {page}/{pages} (totale:{pages})</p>{nxt}</body></html>").encode()
        self.send_response(200); self.send_header('Content-Type', 'text/html; charset=utf-8'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

if __name__ == '__main__':
    p = argparse.ArgumentParser(); p.add_argument('executable'); p.add_argument('--runs', type=int, default=5); p.add_argument('--pages', type=int, default=2); a = p.parse_args()
    if a.runs < 0 or not 1 <= a.pages <= 100: p.error('runs must be nonnegative and pages must be between 1 and 100')
    server = Server(('127.0.0.1', 0), Handler); threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        for courses in (1, 10, 50):
            before = server.requests
            result = subprocess.run([a.executable, str(server.server_port), str(courses), str(a.pages), str(a.runs)], text=True, capture_output=True, timeout=300)
            if result.returncode:
                raise RuntimeError(f'fixture failed ({result.returncode}): {result.stderr}')
            requests = server.requests - before
            if requests != 1 + (a.runs + 1) * courses * a.pages:
                raise RuntimeError('unexpected request count')
            samples = json.loads(result.stdout)
            for sample in samples:
                if sample['loads'] != courses * a.pages or sample['recordings'] != courses * a.pages:
                    raise RuntimeError('incomplete sample')
                print(json.dumps({'courses': courses, 'run': sample['run'], 'requests': sample['loads'], **sample}), flush=True)
    finally: server.shutdown(); server.server_close()
