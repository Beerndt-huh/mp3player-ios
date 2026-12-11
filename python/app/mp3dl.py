"""The downloader's Python side, run inside the app by the embedded interpreter (MP3Player/Python).

Every function takes one JSON text and returns one JSON text, so the Swift side needs only one C call. Errors never
escape: they come back as {"error": ..., "log": [...]}.

iOS cannot start other programs, so nothing here may use ffmpeg, Deno or Node: the audio is downloaded as it is
(AAC in .m4a when YouTube has it; the app converts it to MP3), and YouTube's JavaScript challenges are answered in
Apple's WebKit by the yt-dlp-apple-webkit-jsi plugin.
"""
import json
import os
import sys
import traceback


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
        # AAC first: iOS decodes it natively; anything else as a fallback
        'format': 'bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio',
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


def probe(arg):
    return _answer(_probe, arg)


def audio(arg):
    return _answer(_audio, arg)
