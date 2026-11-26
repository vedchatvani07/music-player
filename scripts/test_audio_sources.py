import urllib.request
import json
import subprocess
import os

def test_innertube(vid):
    print(f"\n--- Testing InnerTube direct player API for {vid} ---")
    clients = [
        {
            'clientName': 'ANDROID_VR',
            'clientVersion': '1.61.48',
            'userAgent': 'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 14; en_US; Quest 3; Build/UP1A.231005.007.A1; Cronet/132.0.6808.3)',
        },
        {
            'clientName': 'IOS',
            'clientVersion': '20.10.4',
            'deviceMake': 'Apple',
            'deviceModel': 'iPhone16,2',
            'userAgent': 'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_1_0 like Mac OS X;)',
        },
        {
            'clientName': 'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
            'clientVersion': '2.0',
            'userAgent': 'Mozilla/5.0 (PlayStation 4 3.11) AppleWebKit/537.78 (KHTML, like Gecko)',
        },
        {
            'clientName': 'WEB_CREATOR',
            'clientVersion': '1.20241118.01.00',
            'userAgent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
        }
    ]
    for c in clients:
        body = json.dumps({
            'context': {'client': {**c, 'hl': 'en', 'gl': 'IN'}},
            'videoId': vid,
            'contentCheckOk': True,
            'racyCheckOk': True
        }).encode('utf-8')
        req = urllib.request.Request(
            'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
            data=body,
            headers={'User-Agent': c['userAgent'], 'Content-Type': 'application/json'}
        )
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                data = json.loads(r.read())
                formats = data.get('streamingData', {}).get('adaptiveFormats', [])
                audio_formats = [f for f in formats if f.get('mimeType', '').startswith('audio/')]
                direct_urls = [f.get('url') for f in audio_formats if f.get('url')]
                cipher_urls = [f for f in audio_formats if 'signatureCipher' in f or 'cipher' in f]
                print(f"[{c['clientName']}] Status: {data.get('playabilityStatus', {}).get('status')}, adaptive audio formats: {len(audio_formats)}, direct URLs: {len(direct_urls)}, cipher/signature: {len(cipher_urls)}")
                if direct_urls:
                    print(f"   -> Example direct URL: {direct_urls[0][:100]}...")
        except Exception as e:
            print(f"[{c['clientName']}] Error: {e}")

def test_ytdlp(vid):
    print(f"\n--- Testing yt-dlp binary for {vid} ---")
    ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
    if not os.path.exists(ytdlp_bin):
        print(f"Binary not found: {ytdlp_bin}")
        return
    url = f"https://www.youtube.com/watch?v={vid}"
    cmd = [
        ytdlp_bin,
        "-f", "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio/best",
        "--get-url",
        "--no-playlist",
        "--no-warnings",
        "--no-check-certificates",
        url
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
        print("yt-dlp return code:", res.returncode)
        lines = [l.strip() for l in res.stdout.strip().splitlines() if l.strip().startswith('http')]
        if lines:
            print(f"yt-dlp SUCCESS. Resolved stream URL: {lines[0][:100]}...")
        else:
            print("yt-dlp STDOUT:", res.stdout[:300])
            print("yt-dlp STDERR:", res.stderr[:300])
    except Exception as e:
        print(f"yt-dlp error: {e}")

if __name__ == '__main__':
    test_innertube('dQw4w9WgXcQ')
    test_ytdlp('dQw4w9WgXcQ')
