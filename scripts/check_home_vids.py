import subprocess

ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
vids = [
    ('Starboy', '4NRHQqQn3Xw'),
    ('Bohemian Rhapsody', 'fJ9rUzIMcZQ'),
    ('Shape of You', 'JGwWNGJdvx8'),
    ('Blinding Lights', '4fndeDfaWCg'),
    ('Sugar', '09R8_2nJtjg'),
    ('Kesariya', 'kJQP7kiw5Fk'),
    ('Brown Munde', 'dCmp56tSSmA'),
]

for title, vid in vids:
    url = f"https://www.youtube.com/watch?v={vid}"
    cmd = [ytdlp_bin, "-f", "bestaudio[ext=m4a]/bestaudio", "--get-url", "--no-warnings", "--no-check-certificates", url]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
    ok = res.returncode == 0 and res.stdout.strip().startswith('http')
    print(f"[{'OK' if ok else 'FAIL'}] {title} ({vid}): {res.stdout.strip()[:60] if ok else res.stderr.strip()[:60]}")
