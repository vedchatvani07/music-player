import subprocess
import os

ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
for vid in ['4NRHQqQn3Xw', 'fJ9rUzIMcZQ']:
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
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=15)
    print(f"\n--- yt-dlp test for {vid} ---")
    print("Return code:", res.returncode)
    lines = [l.strip() for l in res.stdout.strip().splitlines() if l.strip().startswith('http')]
    if lines:
        print("Success URL:", lines[0][:90])
    else:
        print("STDOUT:", res.stdout[:200])
        print("STDERR:", res.stderr[:200])
