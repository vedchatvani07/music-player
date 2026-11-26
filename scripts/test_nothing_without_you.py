import urllib.request
import urllib.parse
import json
import subprocess

title = "Nothing Without You"
artist = "The Weeknd"

print(f"Testing resolution for '{title}' by '{artist}'...")

# 1. JioSaavn
query = f"{title} {artist}".strip()
search_url = f"https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=5&p=1&q={urllib.parse.quote(query)}"
req = urllib.request.Request(search_url, headers={'User-Agent': 'Mozilla/5.0'})
try:
    with urllib.request.urlopen(req, timeout=5) as r:
        data = json.loads(r.read().decode('utf-8'))
        results = data.get('results', [])
        print(f"JioSaavn results count: {len(results)}")
        for idx, s in enumerate(results[:3]):
            print(f"  [{idx+1}] Title: {s.get('title')}, Subtitle: {s.get('subtitle')}, Dur: {s.get('more_info',{}).get('duration')}")
            enc = s.get('encrypted_media_url') or s.get('more_info', {}).get('encrypted_media_url')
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
                        clean = f"https://aac.saavncdn.com{parsed.path}"
                        print(f"       -> JioSaavn 320k URL: {clean}")
                        break
except Exception as e:
    print(f"JioSaavn error: {e}")

# 2. yt-dlp
ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
cmd = [ytdlp_bin, "-f", "bestaudio[ext=m4a]/bestaudio", "--get-url", "--no-warnings", f"ytsearch1:{title} {artist} official audio"]
try:
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
    lines = [l.strip() for l in res.stdout.strip().splitlines() if l.startswith('http')]
    if lines:
        print(f"yt-dlp URL: {lines[0][:80]}...")
except Exception as e:
    print(f"yt-dlp error: {e}")
