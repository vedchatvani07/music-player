import subprocess
import os
import time
import json
import urllib.parse
import urllib.request

EDGE_PATH = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
CHROME_PATH = r"C:\Program Files\Google\Chrome\Application\chrome.exe"
BROWSER = EDGE_PATH if os.path.exists(EDGE_PATH) else CHROME_PATH

def resolve_saavn_url(title, artist):
    query = f"{title} {artist}".trim() if hasattr(str, 'trim') else f"{title} {artist}".strip()
    search_url = f"https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=5&p=1&q={urllib.parse.quote(query)}"
    req = urllib.request.Request(search_url, headers={'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'})
    with urllib.request.urlopen(req, timeout=5) as r:
        data = json.loads(r.read().decode('utf-8'))
        results = data.get('results', [])
        for song in results:
            enc = song.get('encrypted_media_url') or song.get('more_info', {}).get('encrypted_media_url')
            if enc:
                token_body = urllib.parse.urlencode({
                    '__call': 'song.generateAuthToken',
                    '_format': 'json',
                    'bitrate': '320',
                    'url': enc
                }).encode('utf-8')
                treq = urllib.request.Request('https://www.jiosaavn.com/api.php', data=token_body, headers={'User-Agent': 'Mozilla/5.0'})
                with urllib.request.urlopen(treq, timeout=5) as tr:
                    tdata = json.loads(tr.read().decode('utf-8'))
                    auth_url = tdata.get('auth_url')
                    if auth_url:
                        parsed = urllib.parse.urlparse(auth_url)
                        return f"https://aac.saavncdn.com{parsed.path}"
    return None

def resolve_ytdlp_url(query):
    ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
    cmd = [ytdlp_bin, "-f", "bestaudio[ext=m4a]/bestaudio", "--get-url", "--no-warnings", query]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
    for line in res.stdout.strip().splitlines():
        if line.startswith('http'):
            return line.strip()
    return None

def test_playback_in_browser(song_name, stream_url):
    print(f"\n==================================================")
    print(f"Testing Real Audio Playback in Edge/WebView2 Engine:")
    print(f"Song: {song_name}")
    print(f"Stream URL: {stream_url[:80]}...")
    print(f"==================================================")

    result_file = os.path.abspath("scripts/playback_result.json")
    if os.path.exists(result_file):
        os.remove(result_file)

    html_content = f"""<!DOCTYPE html>
<html>
<head>
    <meta charset="utf-8">
    <meta name="referrer" content="no-referrer">
    <title>Playback Verification</title>
</head>
<body style="background:#111; color:#fff; font-family:sans-serif; padding:20px;">
    <h2>MELØ Audio Engine Playback Verifier</h2>
    <div id="status">Initializing...</div>
    <div id="time">currentTime: 0.0s</div>
    <audio id="player" controls autoplay></audio>
    <script>
        const audio = document.getElementById('player');
        audio.referrerPolicy = 'no-referrer';
        audio.src = {json.dumps(stream_url)};
        
        const log = [];
        function record(evt, extra) {{
            const item = {{ event: evt, time: audio.currentTime, readyState: audio.readyState, extra: extra || null }};
            log.push(item);
            document.getElementById('status').innerText = 'Event: ' + evt + ' | currentTime: ' + audio.currentTime.toFixed(2) + 's';
            document.getElementById('time').innerText = 'currentTime: ' + audio.currentTime.toFixed(2) + 's';
        }}

        audio.addEventListener('loadstart', () => record('loadstart'));
        audio.addEventListener('loadedmetadata', () => record('loadedmetadata', {{ duration: audio.duration }}));
        audio.addEventListener('loadeddata', () => record('loadeddata'));
        audio.addEventListener('canplay', () => record('canplay'));
        audio.addEventListener('playing', () => record('playing'));
        audio.addEventListener('timeupdate', () => {{
            record('timeupdate');
            if (audio.currentTime >= 2.2) {{
                // Playback requirement met! Save results
                const result = {{
                    success: true,
                    currentTime: audio.currentTime,
                    duration: audio.duration,
                    events: log
                }};
                fetch('http://127.0.0.1:9998/report', {{
                    method: 'POST',
                    body: JSON.stringify(result)
                }}).catch(() => {{}});
            }}
        }});
        audio.addEventListener('error', (e) => {{
            record('error', {{ code: audio.error ? audio.error.code : 'unknown', message: audio.error ? audio.error.message : '' }});
            fetch('http://127.0.0.1:9998/report', {{
                method: 'POST',
                body: JSON.stringify({{ success: false, error: audio.error ? audio.error.code : 4, events: log }})
            }}).catch(() => {{}});
        }});

        audio.play().catch(e => record('play_rejected', {{ message: e.message }}));
    </script>
</body>
</html>
"""
    html_path = os.path.abspath("scripts/verify_playback.html")
    with open(html_path, "w", encoding="utf-8") as f:
        f.write(html_content)

    # Start a tiny HTTP server to receive the report and serve the HTML
    import http.server
    import socketserver
    import threading

    test_result = {'received': False, 'data': None}

    class ReportHandler(http.server.SimpleHTTPRequestHandler):
        def do_POST(self):
            if self.path == '/report':
                content_len = int(self.headers.get('Content-Length', 0))
                post_body = self.rfile.read(content_len).decode('utf-8')
                test_result['received'] = True
                test_result['data'] = json.loads(post_body)
                self.send_response(200)
                self.send_header('Access-Control-Allow-Origin', '*')
                self.end_headers()
                self.wfile.write(b'OK')
            else:
                self.send_response(404)
                self.end_headers()

        def do_OPTIONS(self):
            self.send_response(200)
            self.send_header('Access-Control-Allow-Origin', '*')
            self.send_header('Access-Control-Allow-Methods', 'POST, GET, OPTIONS')
            self.send_header('Access-Control-Allow-Headers', '*')
            self.end_headers()

        def log_message(self, format, *args):
            pass

    httpd = socketserver.TCPServer(('127.0.0.1', 9998), ReportHandler)
    server_thread = threading.Thread(target=httpd.serve_forever)
    server_thread.daemon = True
    server_thread.start()

    # Launch Edge/Chrome with autoplay enabled and user-gesture bypass
    cmd = [
        BROWSER,
        "--no-first-run",
        "--no-default-browser-check",
        "--autoplay-policy=no-user-gesture-required",
        f"file:///{html_path.replace(os.sep, '/')}"
    ]
    proc = subprocess.Popen(cmd)

    start_wait = time.time()
    while time.time() - start_wait < 15:
        if test_result['received']:
            break
        time.sleep(0.3)

    proc.terminate()
    httpd.shutdown()

    if test_result['received']:
        data = test_result['data']
        print(f"\nPlayback Status: {'SUCCESS' if data.get('success') else 'FAILED'}")
        print(f"Final currentTime: {data.get('currentTime', 0):.2f}s (duration: {data.get('duration', 0):.2f}s)")
        print("Logged Events:")
        for ev in data.get('events', []):
            if ev['event'] in ['loadedmetadata', 'canplay', 'playing', 'error'] or ev['time'] >= 2.0:
                print(f"  -> [{ev['event']}] at {ev['time']:.2f}s (readyState: {ev['readyState']}) extra: {ev.get('extra')}")
        return data.get('success', False) and data.get('currentTime', 0) >= 2.0
    else:
        print("Playback timed out waiting for report.")
        return False

if __name__ == '__main__':
    # 1. Test "How Do I Make You Love Me? The Weeknd" (JioSaavn Studio CDN)
    saavn_url = resolve_saavn_url("How Do I Make You Love Me?", "The Weeknd")
    if saavn_url:
        ok1 = test_playback_in_browser("How Do I Make You Love Me? - The Weeknd (JioSaavn 320k)", saavn_url)
        print("Test 1 Result:", "PASSED" if ok1 else "FAILED")

    # 2. Test "Starboy - The Weeknd" (JioSaavn Studio CDN)
    starboy_url = resolve_saavn_url("Starboy", "The Weeknd ft. Daft Punk")
    if starboy_url:
        ok2 = test_playback_in_browser("Starboy - The Weeknd (JioSaavn 320k)", starboy_url)
        print("Test 2 Result:", "PASSED" if ok2 else "FAILED")
