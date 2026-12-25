"""Stash download engine: runs yt-dlp inside the app.

iOS cannot start other programs, so there is no ffmpeg and no Deno/Node here:
  * YouTube's JavaScript challenges run in the system JavaScriptCore (`_run_javascript`).
  * Audio and video tracks are fetched as separate files. Swift merges or converts them.

Swift calls `run_job`, `update_engine` and `engine_info` with JSON in, JSON out.
"""
import ctypes
import hashlib
import io
import json
import os
import re
import shutil
import sys
import time
import zipfile

BUNDLED_PACKAGES = os.environ.get('STASH_BUNDLED_PACKAGES', '')
UPDATES_DIR = os.environ.get('STASH_UPDATES_DIR', '')
SITES = ('youtube.com', 'youtu.be', 'youtube-nocookie.com', 'instagram.com', 'tiktok.com')
MAX_ITEMS = 20


class Cancelled(BaseException):
    """BaseException, so yt-dlp's broad `except Exception` handlers cannot swallow it."""


# --- JavaScriptCore -------------------------------------------------------------------------

_jsc_lib = None


def _jsc():
    global _jsc_lib
    if _jsc_lib is None:
        lib = ctypes.CDLL('/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore')
        p = ctypes.c_void_p
        for name, res, args in (
            ('JSGlobalContextCreate', p, [p]),
            ('JSGlobalContextRelease', None, [p]),
            ('JSStringCreateWithUTF8CString', p, [ctypes.c_char_p]),
            ('JSStringRelease', None, [p]),
            ('JSEvaluateScript', p, [p, p, p, p, ctypes.c_int, ctypes.POINTER(p)]),
            ('JSValueToStringCopy', p, [p, p, ctypes.POINTER(p)]),
            ('JSStringGetMaximumUTF8CStringSize', ctypes.c_size_t, [p]),
            ('JSStringGetUTF8CString', ctypes.c_size_t, [p, ctypes.c_char_p, ctypes.c_size_t]),
        ):
            fn = getattr(lib, name)
            fn.restype, fn.argtypes = res, args
        _jsc_lib = lib
    return _jsc_lib


def _run_javascript(code):
    """Evaluate `code` in a fresh context and return what it passed to console.log."""
    js = _jsc()
    ctx = js.JSGlobalContextCreate(None)

    def evaluate(source):
        script = js.JSStringCreateWithUTF8CString(source.encode())
        error = ctypes.c_void_p()
        try:
            value = js.JSEvaluateScript(ctx, script, None, None, 1, ctypes.byref(error))
        finally:
            js.JSStringRelease(script)
        text = js.JSValueToStringCopy(ctx, error.value or value, None)
        if not text:
            raise RuntimeError('JavaScript returned an unreadable value')
        try:
            size = js.JSStringGetMaximumUTF8CStringSize(text)
            buf = ctypes.create_string_buffer(size)
            js.JSStringGetUTF8CString(text, buf, size)
        finally:
            js.JSStringRelease(text)
        result = buf.value.decode('utf-8', 'replace')
        if error.value:
            raise RuntimeError(result)
        return result

    try:
        evaluate('var __out = []; var console = {log: function (x) { __out.push(String(x)); }};'
                 'console.warn = console.error = console.debug = console.info = function () {};')
        evaluate(code)
        return evaluate('__out.join("\\n")')
    finally:
        js.JSGlobalContextRelease(ctx)


def _register_js_provider():
    from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP
    from yt_dlp.extractor.youtube.jsc.provider import (
        JsChallengeProviderError, register_preference, register_provider)

    @register_provider
    class StashJavaScriptCoreJCP(EJSBaseJCP):
        PROVIDER_NAME = 'stash-jsc'
        PROVIDER_VERSION = '1.0'
        JS_RUNTIME_NAME = 'javascriptcore'

        def is_available(self):
            return self._available

        def _run_js_runtime(self, stdin):
            try:
                return _run_javascript(stdin)
            except Exception as e:
                raise JsChallengeProviderError(f'JavaScriptCore: {e}') from e

    @register_preference(StashJavaScriptCoreJCP)
    def _preference(provider, requests):
        return 2000


# --- Loading yt-dlp (bundled copy, or a newer one fetched by update_engine) -----------------

_loaded = None


def _version_key(version):
    return tuple(int(x) for x in re.findall(r'\d+', version))


def _bundled_version():
    with open(os.path.join(BUNDLED_PACKAGES, 'yt_dlp', 'version.py'), encoding='utf-8') as f:
        return re.search(r"__version__ = '([^']+)'", f.read()).group(1)


def _updated_versions():
    if not UPDATES_DIR or not os.path.isdir(UPDATES_DIR):
        return []
    found = [v for v in os.listdir(UPDATES_DIR) if re.fullmatch(r'[\d.]+', v)]
    return sorted(found, key=_version_key, reverse=True)


def _unload():
    global _loaded
    _loaded = None
    for name in [n for n in sys.modules if n.split('.')[0] in ('yt_dlp', 'yt_dlp_ejs')]:
        del sys.modules[name]
    sys.path[:] = [p for p in sys.path if not (UPDATES_DIR and p.startswith(UPDATES_DIR))]


def _load():
    global _loaded
    if _loaded:
        return _loaded
    bundled = _bundled_version()
    newer = [v for v in _updated_versions() if _version_key(v) > _version_key(bundled)]
    for path in [os.path.join(UPDATES_DIR, v) for v in newer] + [None]:
        _unload()
        if path:
            sys.path.insert(0, path)
        try:
            import yt_dlp
            _register_js_provider()
            _loaded = yt_dlp
            return yt_dlp
        except Exception:
            if path is None:
                raise
            shutil.rmtree(path, ignore_errors=True)  # A broken update must not brick the app.


# --- Choosing formats iOS can play without ffmpeg -------------------------------------------

_PLAYABLE_VIDEO = ('avc', 'h264', 'hvc', 'hev', 'h265', 'bytevc1')


def _is_plain(f):
    return f.get('protocol') in ('http', 'https', 'http_dash_segments') and not f.get('has_drm')


def _short_side(f):
    sides = [s for s in (f.get('width'), f.get('height')) if s]
    return min(sides) if sides else 0


def _choose_formats(ctx, kind, max_side):
    """Return the formats to fetch: one combined file, or [video, audio], or [audio]."""
    formats = [f for f in ctx['formats'] if _is_plain(f)]  # ordered worst to best
    audio = [f for f in formats if f.get('vcodec') == 'none' and f.get('acodec') != 'none'
             and f.get('ext') in ('m4a', 'mp4') and (f.get('audio_channels') or 2) <= 2
             and 'drc' not in str(f.get('format_id'))]

    def playable(f):
        codec = f.get('vcodec')
        # Instagram and TikTok sometimes leave the codec out. Those files are H.264 or HEVC.
        return (f.get('ext') in ('mp4', 'mov') and codec != 'none'
                and (codec is None or codec.lower().startswith(_PLAYABLE_VIDEO)))

    video = [f for f in formats if playable(f)]
    combined = [f for f in video if f.get('acodec') != 'none']
    if kind == 'mp3':
        if audio:
            return [audio[-1]]
        # TikTok and some Instagram posts: use the smallest file that has sound.
        return [min(combined, key=_short_side)] if combined else []

    candidates = combined + ([f for f in video if f.get('acodec') == 'none'] if audio or not combined else [])
    if not candidates:
        return []
    fitting = [f for f in candidates if _short_side(f) <= max_side]
    if fitting:
        best_side = max(map(_short_side, fitting))
        pool = [f for f in fitting if _short_side(f) == best_side]
    else:
        smallest = min(map(_short_side, candidates))
        pool = [f for f in candidates if _short_side(f) == smallest]
    ranked = [f for f in formats if f in pool]
    # At the same size, H.264 is the safest choice for Photos and other apps.
    ranked = [f for f in ranked if (f.get('vcodec') or '').lower().startswith(('avc', 'h264'))] or ranked
    best = ranked[-1]
    if best.get('acodec') == 'none' and audio:
        return [best, audio[-1]]
    return [best]


# --- Jobs -----------------------------------------------------------------------------------

_ERRORS = (  # (pattern, code) checked in order. Swift turns codes into messages.
    (r'not a bot|confirm you.re not|HTTP Error 429|rate.?limit', 'blocked'),
    (r'confirm your age|age.restricted|inappropriate', 'age'),
    (r'login required|log ?in|sign in|cookies|empty media response|registered users', 'login'),
    (r'private', 'private'),
    (r'DRM', 'drm'),
    (r'not available in your|geo.?restrict|country', 'region'),
    (r'live event will begin|premieres in|is live|live stream', 'live'),
    (r'requested format', 'format'),  # before 'gone': the full text says "is not available"
    (r'removed|unavailable|not available|does not exist|HTTP Error 404', 'gone'),
    (r'no video|no playable', 'format'),
    (r'timed out|getaddrinfo|nodename nor servname|connection|network|resolve', 'network'),
)


def _classify(message):
    return next((code for pattern, code in _ERRORS if re.search(pattern, message, re.I)), 'unknown')


def _is_supported(url):
    match = re.match(r'https?://([^/?#:@]+)(?::\d+)?(?:[/?#]|$)', url, re.I)
    host = match.group(1).lower() if match else ''
    return any(host == site or host.endswith('.' + site) for site in SITES)


def run_job(raw, callback=0):
    """Download one link. `callback` is the address of `int (*)(const char *json)`.

    The callback receives progress and returns nonzero to cancel. It is also polled during
    extraction, through the logger.
    """
    job = json.loads(raw)
    report = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_char_p)(callback) if callback else (lambda _: 0)
    log = []

    def send(stage, **extra):
        payload = json.dumps({'id': job['id'], 'stage': stage, **extra}).encode()
        if report(payload):
            raise Cancelled

    class Logger:
        def debug(self, msg):
            log.append(msg)
            send('log')

        info = debug

        def warning(self, msg):
            self.debug('WARNING: ' + msg)

        def error(self, msg):
            log.append('ERROR: ' + msg)

    try:
        if not _is_supported(job['url']):
            return json.dumps({'ok': False, 'code': 'unsupported', 'error': 'Unsupported link'})
        send('preparing')
        yt_dlp = _load()
        items = _download(yt_dlp, job, send, Logger())
        if not items:
            return json.dumps({'ok': False, 'code': 'format', 'error': 'No video found', 'log': log[-40:]})
        return json.dumps({'ok': True, 'items': items, 'log': log[-40:]})
    except Cancelled:
        return json.dumps({'ok': False, 'code': 'cancelled', 'error': 'Cancelled'})
    except Exception as e:
        message = re.sub(r'\x1b\[[0-9;]*m', '', str(e)) or type(e).__name__
        code = _classify(message)
        if code == 'format' and job['kind'] == 'mp3':
            code = 'silent'
        return json.dumps({'ok': False, 'code': code, 'error': message[:600], 'log': log[-40:]})


def _download(yt_dlp, job, send, logger):
    kind, workdir = job['kind'], job['workdir']
    os.makedirs(workdir, exist_ok=True)
    state = {'last': 0.0, 'title': None}
    plan = {}  # video id -> [expected bytes per file]

    def selector(ctx):
        chosen = _choose_formats(ctx, kind, job.get('max_side') or 1080)
        plan['sizes'] = [f.get('filesize') or f.get('filesize_approx') or 0 for f in chosen]
        plan['done'], plan['index'] = 0, 0
        yield from chosen

    def hook(d):
        info = d.get('info_dict') or {}
        sizes, index = plan.get('sizes') or [0], plan.get('index', 0)
        if d['status'] == 'finished':
            plan['done'] = plan.get('done', 0) + (d.get('total_bytes') or d.get('downloaded_bytes') or 0)
            plan['index'] = index + 1
            return
        now = time.monotonic()
        if d['status'] != 'downloading' or now - state['last'] < 0.2:
            return
        state['last'] = now
        got = d.get('downloaded_bytes') or 0
        if all(sizes):
            fraction = (plan['done'] + got) / sum(sizes)
        else:
            total = d.get('total_bytes') or d.get('total_bytes_estimate') or 0
            fraction = (index + (got / total if total else 0)) / len(sizes)
        send('downloading', title=info.get('title'), fraction=max(0.0, min(fraction, 1.0)), speed=d.get('speed'),
             thumbnail=info.get('thumbnail'))

    options = {
        'format': selector,
        'outtmpl': {'default': os.path.join(workdir, '%(id).60B.%(format_id)s.%(ext)s')},
        'cachedir': job.get('cachedir') or False,
        'noplaylist': True,
        'playlist_items': f'1:{MAX_ITEMS}',
        'logger': logger,
        'progress_hooks': [hook],
        'noprogress': True,
        'fixup': 'never',
        'retries': 5,
        'fragment_retries': 5,
        'socket_timeout': 20,
        'updatetime': False,
        'ffmpeg_location': '/nonexistent',
        'match_filter': yt_dlp.match_filter_func('!is_live & live_status!=?is_upcoming'),
    }
    if job.get('cookiefile') and os.path.exists(job['cookiefile']):
        options['cookiefile'] = job['cookiefile']

    with yt_dlp.YoutubeDL(options) as ydl:
        send('looking_up')
        info = ydl.extract_info(job['url'], download=True)
        entries = [e for e in info['entries'] if e] if info and 'entries' in info else [info]
        items = [_describe(ydl, e, workdir, n) for n, e in enumerate(entries) if e]
        items = [i for i in items if i]
        if not items and entries and any(e and e.get('live_status') in ('is_live', 'is_upcoming') for e in entries):
            raise RuntimeError('This is a live stream')
        return items


def _describe(ydl, info, workdir, number):
    files = []
    for d in info.get('requested_downloads') or []:
        path = d.get('filepath') or d.get('_filename')
        if path and os.path.exists(path):
            files.append({
                'path': path,
                'video': d.get('vcodec') != 'none',
                'audio': d.get('acodec') != 'none',
            })
    if not files:
        return None
    title = info.get('title') or info.get('description') or info.get('id') or 'Untitled'
    if info.get('extractor_key') in ('TikTok', 'Instagram') and info.get('description'):
        title = info['description']  # Their titles are generic ("Video by ...").
    return {
        'title': ' '.join(title.split())[:120],
        'author': info.get('channel') or info.get('uploader') or info.get('uploader_id') or '',
        'site': info.get('extractor_key') or '',
        'duration': info.get('duration') or 0,
        'files': files,
        'thumbnail': _thumbnail(ydl, info, os.path.join(workdir, f'thumb{number}')),
    }


def _thumbnail(ydl, info, path):
    try:
        with ydl.urlopen(info['thumbnail']) as response, open(path, 'wb') as f:
            f.write(response.read(15_000_000))
        return path
    except Exception:
        return None  # Artwork is optional.


# --- Updating yt-dlp ------------------------------------------------------------------------

def engine_info(_raw='{}', _callback=0):
    try:
        return json.dumps({'ok': True, 'version': _load().version.__version__})
    except Exception as e:
        return json.dumps({'ok': False, 'code': 'unknown', 'error': str(e)})


def _fetch(url):
    import ssl
    import urllib.request
    import certifi
    context = ssl.create_default_context(cafile=certifi.where())
    with urllib.request.urlopen(url, timeout=30, context=context) as response:
        return response.read()


def _fetch_wheel(project, version, dest):
    meta = json.loads(_fetch(f'https://pypi.org/pypi/{project}/{version}/json'))
    wheel = next(u for u in meta['urls'] if u['filename'].endswith('-py3-none-any.whl'))
    data = _fetch(wheel['url'])
    if hashlib.sha256(data).hexdigest() != wheel['digests']['sha256']:
        raise RuntimeError(f'{project} failed its integrity check')
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        z.extractall(dest)


def update_engine(_raw='{}', _callback=0):
    """Install the latest yt-dlp from PyPI, with the solver scripts it pins."""
    try:
        current = _load().version.__version__
        meta = json.loads(_fetch('https://pypi.org/pypi/yt-dlp/json'))
        latest = meta['info']['version']
        if _version_key(latest) <= _version_key(current):
            return json.dumps({'ok': True, 'version': current, 'updated': False})
        solver = next(m.group(1) for r in meta['info']['requires_dist']
                      if (m := re.match(r'yt-dlp-ejs==([\d.]+)', r)))
        staging = os.path.join(UPDATES_DIR, 'staging')
        shutil.rmtree(staging, ignore_errors=True)
        os.makedirs(staging)
        _fetch_wheel('yt-dlp', latest, staging)
        _fetch_wheel('yt-dlp-ejs', solver, staging)
        final = os.path.join(UPDATES_DIR, '.'.join(map(str, _version_key(latest))))
        shutil.rmtree(final, ignore_errors=True)
        os.rename(staging, final)
        _unload()
        version = _load().version.__version__
        if _version_key(version) != _version_key(latest):
            raise RuntimeError(f'Version {latest} does not work with this app')
        for old in _updated_versions()[1:]:
            shutil.rmtree(os.path.join(UPDATES_DIR, old), ignore_errors=True)
        return json.dumps({'ok': True, 'version': version, 'updated': True})
    except Exception as e:
        return json.dumps({'ok': False, 'code': _classify(str(e)), 'error': str(e)[:600]})
