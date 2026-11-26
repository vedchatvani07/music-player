import urllib.request
import json

def test_headers():
    # 1. Get a fresh direct URL from ANDROID_VR
    c = {
        'clientName': 'ANDROID_VR',
        'clientVersion': '1.61.48',
        'userAgent': 'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 14; en_US; Quest 3; Build/UP1A.231005.007.A1; Cronet/132.0.6808.3)',
        'hl': 'en',
        'gl': 'IN'
    }
    body = json.dumps({
        'context': {'client': c},
        'videoId': 'dQw4w9WgXcQ',
        'contentCheckOk': True,
        'racyCheckOk': True
    }).encode('utf-8')
    req = urllib.request.Request(
        'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
        data=body,
        headers={'User-Agent': c['userAgent'], 'Content-Type': 'application/json'}
    )
    with urllib.request.urlopen(req, timeout=5) as r:
        data = json.loads(r.read())
        formats = data.get('streamingData', {}).get('adaptiveFormats', [])
        audio_urls = [f.get('url') for f in formats if f.get('mimeType', '').startswith('audio/') and f.get('url')]
        url = audio_urls[0]
        print(f"Got URL: {url[:80]}...")

    # Test 1: Bare GET request (Range: bytes=0-1024)
    print("\n--- Test 1: Bare GET with Range: bytes=0-1024 ---")
    try:
        r1 = urllib.request.Request(url, headers={'Range': 'bytes=0-1024', 'User-Agent': 'Mozilla/5.0'})
        with urllib.request.urlopen(r1, timeout=5) as resp:
            print(f"Status: {resp.status}, Content-Range: {resp.headers.get('Content-Range')}, Content-Type: {resp.headers.get('Content-Type')}")
    except Exception as e:
        print(f"Test 1 failed: {e}")

    # Test 2: GET with Origin: http://tauri.localhost
    print("\n--- Test 2: GET with Origin: http://tauri.localhost ---")
    try:
        r2 = urllib.request.Request(url, headers={
            'Range': 'bytes=0-1024',
            'Origin': 'http://tauri.localhost',
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
        })
        with urllib.request.urlopen(r2, timeout=5) as resp:
            print(f"Status: {resp.status}, Content-Range: {resp.headers.get('Content-Range')}")
    except Exception as e:
        print(f"Test 2 failed: {e}")

    # Test 3: GET with Referer: http://tauri.localhost
    print("\n--- Test 3: GET with Referer: http://tauri.localhost ---")
    try:
        r3 = urllib.request.Request(url, headers={
            'Range': 'bytes=0-1024',
            'Referer': 'http://tauri.localhost/',
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
        })
        with urllib.request.urlopen(r3, timeout=5) as resp:
            print(f"Status: {resp.status}, Content-Range: {resp.headers.get('Content-Range')}")
    except Exception as e:
        print(f"Test 3 failed: {e}")

    # Test 4: Check if yt-dlp URL works the same way
    print("\n--- Test 4: yt-dlp extracted URL ---")
    import subprocess
    ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
    res = subprocess.run([ytdlp_bin, "-f", "bestaudio[ext=m4a]/bestaudio", "--get-url", "https://www.youtube.com/watch?v=dQw4w9WgXcQ"], capture_output=True, text=True)
    yt_url = res.stdout.strip()
    try:
        r4 = urllib.request.Request(yt_url, headers={'Range': 'bytes=0-1024', 'User-Agent': 'Mozilla/5.0'})
        with urllib.request.urlopen(r4, timeout=5) as resp:
            print(f"yt-dlp URL Status: {resp.status}, Content-Range: {resp.headers.get('Content-Range')}")
    except Exception as e:
        print(f"Test 4 bare failed: {e}")

    try:
        r5 = urllib.request.Request(yt_url, headers={'Range': 'bytes=0-1024', 'Origin': 'http://tauri.localhost'})
        with urllib.request.urlopen(r5, timeout=5) as resp:
            print(f"yt-dlp URL with Origin Status: {resp.status}")
    except Exception as e:
        print(f"yt-dlp URL with Origin failed: {e}")

test_headers()
