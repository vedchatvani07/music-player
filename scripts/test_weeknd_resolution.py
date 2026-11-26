import urllib.request
import urllib.parse
import json
import subprocess

def test_jiosaavn():
    print("\n--- 1. Testing JioSaavn for 'How Do I Make You Love Me? The Weeknd' ---")
    query = "How Do I Make You Love Me? The Weeknd"
    url = f"https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=5&p=1&q={urllib.parse.quote(query)}"
    try:
        req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'})
        with urllib.request.urlopen(req, timeout=5) as resp:
            data = json.loads(resp.read())
            results = data.get('results', [])
            print(f"JioSaavn results count: {len(results)}")
            for idx, r in enumerate(results[:3]):
                print(f"Result {idx+1}: title='{r.get('title')}', more_info title='{r.get('more_info',{}).get('song')}', duration={r.get('more_info',{}).get('duration')}")
                enc_url = r.get('encrypted_media_url') or r.get('more_info', {}).get('encrypted_media_url')
                print(f"  encrypted_media_url: {enc_url}")
    except Exception as e:
        print(f"JioSaavn error: {e}")

def test_ytmusic_search_and_ytdlp():
    print("\n--- 2. Testing YouTube / yt-dlp for 'How Do I Make You Love Me? The Weeknd' ---")
    ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
    target = "ytsearch1:How Do I Make You Love Me? The Weeknd official audio"
    cmd = [
        ytdlp_bin,
        "-f", "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio/best",
        "--get-url",
        "--no-playlist",
        "--no-warnings",
        "--no-check-certificates",
        target
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        print("yt-dlp return code:", res.returncode)
        lines = [l.strip() for l in res.stdout.strip().splitlines() if l.strip().startswith('http')]
        if lines:
            print(f"Resolved yt-dlp URL: {lines[0][:100]}...")
            # Test HEAD request on the URL
            head_req = urllib.request.Request(lines[0], headers={'Range': 'bytes=0-1024', 'User-Agent': 'Mozilla/5.0'})
            with urllib.request.urlopen(head_req, timeout=5) as r:
                print(f"URL Status: {r.status}, Content-Range: {r.headers.get('Content-Range')}, Content-Type: {r.headers.get('Content-Type')}")
        else:
            print("yt-dlp STDOUT:", res.stdout)
            print("yt-dlp STDERR:", res.stderr)
    except Exception as e:
        print(f"Error: {e}")

if __name__ == '__main__':
    test_jiosaavn()
    test_ytmusic_search_and_ytdlp()
