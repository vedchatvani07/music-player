import os
import sys

def _bootstrap_local_deps():
    # Render persists only project files: yt-dlp is vendored into
    # apps/api/python-deps during build (--target). Ensure it's importable
    # regardless of which python runs this script or what the cwd is.
    here = os.path.dirname(os.path.abspath(__file__))
    candidates = [
        os.path.join(os.getcwd(), 'python-deps'),
        os.path.normpath(os.path.join(here, '..', '..', 'python-deps')),
    ]
    for cand in candidates:
        if os.path.isdir(cand) and cand not in sys.path:
            sys.path.insert(0, cand)
            break

_bootstrap_local_deps()

import json
import threading
import queue
import yt_dlp

ydl_opts = {
    'format': '251/140/250/249/bestaudio/18/best',
    'quiet': True,
    'no_warnings': True,
    'skip_download': True,
    'lazy_playlist': True,
    'noplaylist': True,
    'socket_timeout': 10,
    'no_color': True,
    'http_headers': {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    },
    # Android client bypasses datacenter bot checks for YouTube
    'extractor_args': {
        'youtube': {
            'player_client': ['android', 'web'],
        },
        'bilibili': {
            'danmaku': ['false'],
        },
    },
}

def _setup_cookies():
    """Optional YouTube auth via YT_COOKIES env var (Netscape cookie file
    content, e.g. exported with 'Get cookies.txt LOCALLY' for youtube.com).
    Authenticated requests pass the datacenter bot check. Returns the
    cookie file path, or None when unset/invalid."""
    data = os.environ.get('YT_COOKIES', '')
    if not data.strip():
        return None
    try:
        import tempfile
        fd, cookie_path = tempfile.mkstemp(prefix='yt-cookies-', suffix='.txt')
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            f.write(data)
            if not data.endswith('\n'):
                f.write('\n')
        return cookie_path
    except Exception as e:
        print(f'[daemon] cookie setup failed: {e}', file=sys.stderr, flush=True)
        return None

COOKIE_FILE = _setup_cookies()
if COOKIE_FILE:
    ydl_opts['cookiefile'] = COOKIE_FILE
    ydl_opts['extractor_args']['youtube']['player_client'] = [
        'android', 'web',
    ]
    print('[daemon] using YT_COOKIES authentication', file=sys.stderr, flush=True)

thread_local = threading.local()

def get_ydl():
    if not hasattr(thread_local, 'ydl'):
        thread_local.ydl = yt_dlp.YoutubeDL(ydl_opts)
    return thread_local.ydl

print_lock = threading.Lock()
task_queue = queue.PriorityQueue()

def worker_loop():
    # Pre-warm YoutubeDL instance in this thread
    try:
        get_ydl()
    except Exception:
        pass
        
    while True:
        try:
            priority, _, req_id, target_url = task_queue.get()
            try:
                ydl = get_ydl()
                info = ydl.extract_info(target_url, download=False)
                
                # Unpack search results or playlists (e.g. scsearch: or bilisearch:)
                if 'entries' in info and info['entries']:
                    first_entry = next((e for e in info['entries'] if e), None)
                    if first_entry:
                        info = first_entry
                
                stream_url = info.get('url', '')
                http_headers = info.get('http_headers', {})
                
                # Fallback to formats list if url is not at the top level (common for Bilibili, Niconico, SoundCloud)
                if not stream_url and info.get('formats'):
                    audio_formats = [f for f in info['formats'] if f.get('acodec') != 'none' and f.get('url')]
                    if audio_formats:
                        stream_url = audio_formats[-1]['url']
                        if not http_headers:
                            http_headers = audio_formats[-1].get('http_headers', {})
                    elif info['formats']:
                        stream_url = info['formats'][-1].get('url', '')
                        if not http_headers:
                            http_headers = info['formats'][-1].get('http_headers', {})
                
                # Apply origin headers for anti-hotlinking domains
                if 'bilibili.com' in target_url or 'bilivideo' in stream_url or 'akamaized.net' in stream_url:
                    http_headers.setdefault('Referer', 'https://www.bilibili.com/')
                    http_headers.setdefault('User-Agent', 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36')
                elif 'nicovideo.jp' in target_url:
                    http_headers.setdefault('Referer', 'https://www.nicovideo.jp/')
                elif 'soundcloud.com' in target_url or 'media-streaming.soundcloud.cloud' in stream_url:
                    http_headers.setdefault('Referer', 'https://soundcloud.com/')

                headers_json = json.dumps(http_headers) if http_headers else ''
                with print_lock:
                    if headers_json:
                        print(f"{req_id}|{stream_url}|{headers_json}", flush=True)
                    else:
                        print(f"{req_id}|{stream_url}", flush=True)
            except Exception as e:
                with print_lock:
                    print(f"{req_id}|ERROR|{str(e)}", flush=True)
            finally:
                task_queue.task_done()
        except Exception:
            pass

NUM_WORKERS = 8
counter = 0
counter_lock = threading.Lock()

# Launch 8 persistent worker threads
for _ in range(NUM_WORKERS):
    t = threading.Thread(target=worker_loop, daemon=True)
    t.start()

print('READY', flush=True)

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    
    priority = 0
    req_id = ''
    target_url = ''
    
    parts = line.split('|')
    if len(parts) >= 3 and parts[0] in ('HIGH', 'LOW'):
        priority = 0 if parts[0] == 'HIGH' else 1
        req_id = parts[1].strip()
        target_url = '|'.join(parts[2:]).strip()
    elif len(parts) == 2 and parts[0] in ('HIGH', 'LOW'):
        priority = 0 if parts[0] == 'HIGH' else 1
        target_url = parts[1].strip()
        if 'v=' in target_url:
            try:
                req_id = target_url.split('v=')[1].split('&')[0]
            except Exception:
                req_id = target_url
        else:
            req_id = target_url
    else:
        target_url = line
        req_id = line
        
    with counter_lock:
        counter += 1
        c = counter
        
    task_queue.put((priority, c, req_id, target_url))
