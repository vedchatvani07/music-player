import urllib.request
import subprocess

ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
res = subprocess.run([ytdlp_bin, "-f", "bestaudio[ext=m4a]/bestaudio", "--get-url", "https://www.youtube.com/watch?v=dQw4w9WgXcQ"], capture_output=True, text=True)
url = res.stdout.strip()

req2 = urllib.request.Request(url, headers={'Range': 'bytes=0-100', 'User-Agent': 'Mozilla/5.0'})
with urllib.request.urlopen(req2) as resp:
    print("GoogleVideo Response Headers:")
    for k, v in resp.headers.items():
        print(f"  {k}: {v}")
