#!/usr/bin/env python3
"""Writes the SideStore (AltStore-format) source for the app: every published release (tag v*, not a pre-release)
that has MP3Player.ipa, newest first. SideStore reads it from the "sidestore" release and offers the update.

Usage: sidestore-source.py OWNER/REPO > source.json   (needs `gh`, logged in or GH_TOKEN set)
"""
import json
import subprocess
import sys

repo = sys.argv[1]
releases = json.loads(subprocess.run(['gh', 'api', f'repos/{repo}/releases', '--paginate'],
                                     check=True, capture_output=True, text=True).stdout)
versions = []
for r in releases:
    if r['draft'] or r['prerelease'] or not r['tag_name'].startswith('v'):
        continue
    ipa = next((a for a in r['assets'] if a['name'] == 'MP3Player.ipa'), None)
    if not ipa:
        continue
    versions.append({
        'version': r['tag_name'][1:],
        'date': r['published_at'],
        'localizedDescription': (r.get('body') or '').strip()[:2000],
        'downloadURL': ipa['browser_download_url'],
        'size': ipa['size'],
        'minOSVersion': '17.0',
    })
versions.sort(key=lambda v: v['date'], reverse=True)

print(json.dumps({
    'name': 'MP3 Player',
    'identifier': 'de.mp3player.ios.source',
    'sourceURL': f'https://github.com/{repo}/releases/download/sidestore/source.json',
    'apps': [{
        'name': 'MP3 Player',
        'bundleIdentifier': 'de.mp3player.ios',
        'developerName': repo.split('/')[0],
        'subtitle': 'Your MP3s, offline, with a downloader',
        'localizedDescription': 'The MP3 player from the Android app, for iPhone: gapless playback, crossfade, '
                                'equalizer, playlists, stats, scrobbling, and downloads from YouTube or a link '
                                '(yt-dlp inside the app).',
        'iconURL': f'https://raw.githubusercontent.com/{repo}/main/MP3Player/Assets.xcassets/AppIcon.appiconset/icon.png',
        'tintColor': '000000',
        'category': 'entertainment',
        'versions': versions,
        'appPermissions': {'entitlements': [], 'privacy': {}},
    }],
    'news': [],
}, indent=2))
