"""The downloader's Python side, run inside the app by the embedded interpreter (MP3Player/Python).

Every function takes one JSON text and returns one JSON text, so the Swift side needs only one C call. Errors never
escape: they come back as {"error": ..., "log": [...]}.

iOS cannot start other programs, so nothing here may use ffmpeg, Deno or Node: the audio is downloaded as it is
(AAC in .m4a when YouTube has it; the app converts it to MP3), and YouTube's JavaScript challenges are answered in
Apple's WebKit by the yt-dlp-apple-webkit-jsi plugin.

The app's downloader (MP3Player/DownloadService.swift) uses search, info, playlist, version and download, the
equivalents of Android's Downloader.java. A download blocks its thread; another thread asks status() for its
progress and cancel() stops it. Python releases its lock while it waits for the network, so they get through.
"""
import json
import os
import re
import sys
import threading
import traceback

# most songs taken from one playlist link (Downloader.MAX_PLAYLIST)
MAX_PLAYLIST = 200
# AAC first: iOS decodes it natively; anything else as a fallback
AUDIO_FORMAT = 'bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio'


class _Log:
    """yt-dlp's logger: keeps the lines so they can go back to the app (the diagnostics log)."""

    def __init__(self):
        self.lines = []

    def _add(self, level, msg):
        self.lines.append(f'{level} {msg}')
        del self.lines[:-200]

    def debug(self, msg):
        # yt-dlp sends info messages through debug too; real debug lines start with "[debug] "
        self._add('D' if msg.startswith('[debug] ') else 'I', msg)

    def info(self, msg):
        self._add('I', msg)

    def warning(self, msg):
        self._add('W', msg)

    def error(self, msg):
        self._add('E', msg)


def _answer(fn, arg):
    try:
        return json.dumps(fn(json.loads(arg or '{}')))
    except Exception as e:  # noqa: BLE001 - everything goes back to the app
        return json.dumps({'error': f'{type(e).__name__}: {e}', 'trace': traceback.format_exc()})


def _versions():
    import ssl
    from yt_dlp.version import __version__ as ytdlp
    out = {'python': sys.version.split()[0], 'platform': sys.platform, 'openssl': ssl.OPENSSL_VERSION, 'ytdlp': ytdlp}
    from importlib.metadata import version
    try:
        out['ejs'] = version('yt-dlp-ejs')
    except Exception as e:  # noqa: BLE001
        out['ejs'] = f'missing: {e}'
    try:
        from yt_dlp_plugins.extractor.webkit_jsi import __version__ as jsi
        out['webkitJsi'] = jsi
    except Exception as e:  # noqa: BLE001
        out['webkitJsi'] = f'missing: {e}'
    return out


def _probe(req):
    """Checks every piece without YouTube: versions, HTTPS with certifi, and JavaScript in WebKit."""
    out = _versions()
    import ssl
    import urllib.request
    import certifi
    ctx = ssl.create_default_context(cafile=certifi.where())
    try:
        with urllib.request.urlopen('https://www.google.com/generate_204', context=ctx, timeout=20) as r:
            out['https'] = r.status
    except Exception as e:  # noqa: BLE001
        out['https'] = f'failed: {e}'
    if req.get('webkit', True):
        from yt_dlp_plugins.webkit_jsi.lib.easy import WKJSE_Factory, WKJSE_Webview
        from yt_dlp_plugins.webkit_jsi.lib.logging import DefaultLoggerImpl
        logged = []
        with WKJSE_Factory(DefaultLoggerImpl()) as send, WKJSE_Webview(send) as wv:
            # answers come back through console.log (the plugin's wrapper drops return values), as the challenge
            # solver's do
            wv.on_script_log(logged.append)
            wv.execute_js('console.log(6 * 7)')
        args = logged[0].get('argsArr') if logged and isinstance(logged[0], dict) else None
        out['webkit'] = args[0] if args else None
    return out


def _audio(req):
    """Downloads the audio of one video into req['dir'] without converting it. Answers the file and the tags."""
    import yt_dlp
    log = _Log()
    done = {}

    def hook(d):
        if d.get('status') == 'finished':
            done['file'] = d.get('filename')

    opts = {
        'format': AUDIO_FORMAT,
        'outtmpl': os.path.join(req['dir'], '%(id)s.%(ext)s'),
        'noplaylist': True,
        'logger': log,
        'progress_hooks': [hook],
        'noprogress': True,
        'cachedir': req.get('cache') or False,
        'verbose': True,
        'postprocessors': [],
        # the container fix-up needs ffmpeg; the app reads YouTube's (fragmented) .m4a as it is
        'fixup': 'never',
    }
    if req.get('clients'):
        # which YouTube clients to ask (tests use one that needs the JavaScript challenges answered)
        opts['extractor_args'] = {'youtube': {'player_client': req['clients']}}
    try:
        with yt_dlp.YoutubeDL(opts) as ydl:
            info = ydl.extract_info(req['url'], download=True)
            file = done.get('file') or ydl.prepare_filename(info)
    except Exception as e:  # noqa: BLE001
        return {'error': f'{type(e).__name__}: {e}', 'log': log.lines}
    return {
        'file': file,
        'id': info.get('id'),
        'title': info.get('track') or info.get('title'),
        'artist': info.get('artist') or info.get('uploader'),
        'album': info.get('album'),
        'duration': info.get('duration'),
        'ext': info.get('ext'),
        'acodec': info.get('acodec'),
        'abr': info.get('abr'),
        'log': log.lines,
    }


# ---------------------------------------------------------------- the downloader (Downloader.java)

def message(e):
    """Downloader.message: the last "ERROR: …" line of a yt-dlp failure, without the "[site] id: " prefix."""
    m = str(e)
    last = None
    for line in m.split('\n'):
        if line.startswith('ERROR:'):
            last = line[6:].strip()
    if last is None:
        last = m[:300] + '…' if len(m) > 300 else m
    return re.sub(r'^\[\w+] [\w-]+: ', '', last, count=1)


def _failed(e, log):
    """The answer for a failed call: the plain message for the page, the details for the app's log."""
    return {'error': message(e), 'detail': f'{type(e).__name__}: {e}', 'log': log.lines}


def _opts(log, req, **more):
    opts = {
        'logger': log,
        'noprogress': True,
        'quiet': True,
        'cachedir': req.get('cache') or False,
    }
    if req.get('clients'):
        opts['extractor_args'] = {'youtube': {'player_client': req['clients']}}
    opts.update(more)
    return opts


def _nz(v):
    """org.json's optString with firstNonEmpty's rule: None and "null" are empty."""
    return '' if v is None or v == 'null' else str(v)


def _first(a, b):
    return _nz(a) or _nz(b)


def _long(v):
    """optLong: whole seconds (flat entries have durations like 19.0)."""
    try:
        return int(v or 0)
    except (TypeError, ValueError):
        return 0


def _thumb(e):
    """Downloader.thumb: a medium-size picture for lists (the last thumbnail at most 480 wide, else the first)."""
    ts = e.get('thumbnails') or []
    if not ts:
        return _nz(e.get('thumbnail'))
    best = _nz(ts[0].get('url')) if isinstance(ts[0], dict) else ''
    for t in ts:
        if isinstance(t, dict) and 0 < (t.get('width') or 0) <= 480:
            best = _nz(t.get('url'))
    return best


def _search(req):
    """YouTube search: {items: [{url, title, channel, duration, thumb}]} (Downloader.search)."""
    import yt_dlp
    log = _Log()
    q = f"ytsearch{int(req.get('max') or 10)}:{req['query']}"
    try:
        with yt_dlp.YoutubeDL(_opts(log, req, extract_flat='in_playlist')) as ydl:
            o = ydl.extract_info(q, download=False)
    except Exception as e:  # noqa: BLE001
        return _failed(e, log)
    items = []
    for e in (o or {}).get('entries') or []:
        if not isinstance(e, dict):
            continue
        url = _nz(e.get('url'))
        if not url.startswith('http'):
            url = 'https://www.youtube.com/watch?v=' + _nz(e.get('id'))
        items.append({'url': url, 'title': _nz(e.get('title')), 'channel': _first(e.get('channel'), e.get('uploader')),
                      'duration': _long(e.get('duration')), 'thumb': _thumb(e)})
    return {'items': items}


def _info(req):
    """One video's own data (Downloader.info without the guess and the Deezer matches, which the app adds):
    {url, title, channel, duration, thumb, site, artist, track, album}."""
    import yt_dlp
    log = _Log()
    try:
        with yt_dlp.YoutubeDL(_opts(log, req, noplaylist=True, format=AUDIO_FORMAT)) as ydl:
            v = ydl.extract_info(req['url'], download=False)
    except Exception as e:  # noqa: BLE001
        return _failed(e, log)
    return {
        'url': _first(v.get('webpage_url'), req['url']),
        'title': _nz(v.get('title')),
        'channel': _first(v.get('channel'), v.get('uploader')),
        'duration': _long(v.get('duration')),
        'thumb': _first(v.get('thumbnail'), _thumb(v)),
        'site': _nz(v.get('extractor_key')),
        # yt-dlp's music fields (YouTube Music, Bandcamp …), for SongMatcher.guess
        'artist': v.get('artist'),
        'track': v.get('track'),
        'album': v.get('album'),
    }


def _playlist(req):
    """The entries of a playlist link, at most MAX_PLAYLIST: {title, entries: [...]}, yt-dlp's --flat-playlist
    fields that SongMatcher.playlistFrom (in the app) turns into the page's {title, count, items}."""
    import yt_dlp
    log = _Log()
    try:
        with yt_dlp.YoutubeDL(_opts(log, req, extract_flat='in_playlist', playlistend=MAX_PLAYLIST)) as ydl:
            o = ydl.extract_info(req['url'], download=False)
    except Exception as e:  # noqa: BLE001
        return _failed(e, log)
    entries = []
    for e in (o or {}).get('entries') or []:
        if not isinstance(e, dict):
            continue
        ts = [t for t in e.get('thumbnails') or [] if isinstance(t, dict)]
        entries.append({'id': e.get('id'), 'url': e.get('url'), 'title': e.get('title'), 'channel': e.get('channel'),
                        'uploader': e.get('uploader'), 'duration': e.get('duration'), 'thumbnail': e.get('thumbnail'),
                        # playlistFrom takes the last (largest) thumbnail
                        'thumbnails': ts[-1:]})
    return {'title': o.get('title') if o else None, 'entries': entries[:MAX_PLAYLIST]}


def _version(req):
    return _versions()


# downloads in progress: id → {state, pct, downloaded, total, cancel}; written by the download's thread, read by
# status() and cancel() from others
_jobs = {}
_jobs_lock = threading.Lock()


def _download(req):
    """Downloads the audio of req['url'] as req['dir']/audio.<ext> (not converted). Progress: status({id}); cancel({id})
    stops it. Answers {file, title, ext, acodec, abr, duration}, {cancelled: true} or {error, detail, log}."""
    import yt_dlp
    from yt_dlp.utils import DownloadCancelled
    job_id = req['id']
    with _jobs_lock:
        job = _jobs.setdefault(job_id, {})     # cancel() may have come first
        job.update(state='starting', pct=0, downloaded=0, total=0)
        if job.get('cancel'):
            _jobs.pop(job_id, None)
            return {'cancelled': True}
    log = _Log()
    done = {}

    def stop_if_cancelled():
        with _jobs_lock:
            if job.get('cancel'):
                raise DownloadCancelled('cancelled')

    def hook(d):
        stop_if_cancelled()
        total = d.get('total_bytes') or d.get('total_bytes_estimate') or 0
        got = d.get('downloaded_bytes') or 0
        with _jobs_lock:
            job.update(state='downloading', downloaded=got, total=total,
                       pct=max(0, min(100, round(got * 100 / total))) if total else 0)
        if d.get('status') == 'finished':
            done['file'] = d.get('filename')
            with _jobs_lock:
                job.update(state='finished', pct=100)

    opts = _opts(log, req, format=AUDIO_FORMAT, noplaylist=True, progress_hooks=[hook], postprocessors=[],
                 # the container fix-up needs ffmpeg; the app reads YouTube's (fragmented) .m4a as it is
                 fixup='never', updatetime=False,
                 outtmpl=os.path.join(req['dir'], 'audio.%(ext)s'))
    try:
        os.makedirs(req['dir'], exist_ok=True)
        with yt_dlp.YoutubeDL(opts) as ydl:
            # in two steps: looking the video up takes seconds (and answers YouTube's challenges) without calling
            # the progress hook, so a cancel during it is seen in between
            info = ydl.extract_info(req['url'], download=False)
            stop_if_cancelled()
            with _jobs_lock:
                job.update(state='downloading')
            info = ydl.process_ie_result(info, download=True)
            stop_if_cancelled()
            file = done.get('file') or ydl.prepare_filename(info)
    except DownloadCancelled:
        return {'cancelled': True, 'log': log.lines}
    except Exception as e:  # noqa: BLE001
        with _jobs_lock:
            if job.get('cancel'):
                return {'cancelled': True, 'log': log.lines}
        return _failed(e, log)
    finally:
        with _jobs_lock:
            _jobs.pop(job_id, None)
    if not file or not os.path.exists(file):
        return {'error': 'yt-dlp produced no audio file', 'detail': str(file), 'log': log.lines}
    return {'file': file, 'title': info.get('title'), 'ext': info.get('ext'), 'acodec': info.get('acodec'),
            'abr': info.get('abr'), 'duration': info.get('duration'), 'log': log.lines}


def _status(req):
    """How far a download is: {state: starting|downloading|finished|none, pct, downloaded, total}."""
    with _jobs_lock:
        job = _jobs.get(req['id'])
        if job is None:
            return {'state': 'none', 'pct': 0, 'downloaded': 0, 'total': 0}
        return {k: job.get(k, 0) for k in ('state', 'pct', 'downloaded', 'total')}


def _cancel(req):
    """Stops a download at its next progress report (also one that has not started yet)."""
    with _jobs_lock:
        _jobs.setdefault(req['id'], {'state': 'none', 'pct': 0})['cancel'] = True
    return {'ok': True}


def search(arg):
    return _answer(_search, arg)


def info(arg):
    return _answer(_info, arg)


def playlist(arg):
    return _answer(_playlist, arg)


def version(arg):
    return _answer(_version, arg)


def download(arg):
    return _answer(_download, arg)


def status(arg):
    return _answer(_status, arg)


def cancel(arg):
    return _answer(_cancel, arg)


def probe(arg):
    return _answer(_probe, arg)


def audio(arg):
    return _answer(_audio, arg)
