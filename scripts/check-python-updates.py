#!/usr/bin/env python3
"""Daily check (ytdlp-watch.yml): are there newer versions of the downloader's packages than python/requirements.txt
pins? yt-dlp-ejs follows the version the new yt-dlp asks for (they belong together); the others follow PyPI.

Rewrites python/requirements.txt with the new pins and prints a one-line summary ("" when nothing changed).
"""
import json
import re
import urllib.request

REQ = 'python/requirements.txt'


def pypi(name):
    with urllib.request.urlopen(f'https://pypi.org/pypi/{name}/json', timeout=30) as r:
        return json.load(r)


text = open(REQ, encoding='utf-8').read()
pins = dict(re.findall(r'^([A-Za-z0-9_.-]+)==(\S+)', text, re.M))
latest = {}
ytdlp = pypi('yt-dlp')
latest['yt-dlp'] = ytdlp['info']['version']
for req in ytdlp['info'].get('requires_dist') or []:
    m = re.match(r'yt-dlp-ejs\s*==\s*([^;\s]+)\s*;.*extra == "default"', req)
    if m:
        latest['yt-dlp-ejs'] = m.group(1)
for name in pins:
    latest.setdefault(name, pypi(name)['info']['version'])

changes = [f'{n} {pins[n]} → {latest[n]}' for n in pins if latest.get(n) and latest[n] != pins[n]]
for n in pins:
    if latest.get(n) and latest[n] != pins[n]:
        text = re.sub(rf'^{re.escape(n)}==\S+', f'{n}=={latest[n]}', text, flags=re.M)
open(REQ, 'w', encoding='utf-8').write(text)
print(', '.join(changes))
