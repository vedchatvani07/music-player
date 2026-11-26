import subprocess

ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"

tracks = [
    # Trending
    ('Starboy', 'Rif-RTvmmss'),
    ('Bohemian Rhapsody', 'fJ9rUzIMcZQ'),
    ('Shape of You', 'JGwWNGJdvx8'),
    ('Blinding Lights', '4fndeDfaWCg'),
    ('Sugar', '09R8_2nJtjg'),
    # Hindi
    ('Kesariya', 'kJQP7kiw5Fk'),
    ('Apna Bana Le', 'sAzlWScHTc4'),
    ('Chaleya', 'V7LwfY5U5WI'),
    ('Raataan Lambiyan', 'gvyUuxdRdR4'),
    ('Pehle Bhi Main', 'BddP6PYo2gs'),
    # Punjabi
    ('Brown Munde', 'VNs_cCtdbPc'),
    ('Lover', 'vX2cDW8LUWk'),
    ('295', 'cl0a3i2wFcc'),
    ('Softly', 'Hqfp6w3E_p8'),
    ('Born to Shine', 'Vns8pXfJ6pY'),
]

for title, vid in tracks:
    url = f"https://www.youtube.com/watch?v={vid}"
    cmd = [ytdlp_bin, "-f", "bestaudio[ext=m4a]/bestaudio", "--get-url", "--no-warnings", "--no-check-certificates", url]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=8)
        ok = res.returncode == 0 and res.stdout.strip().startswith('http')
        print(f"[{'OK' if ok else 'FAIL'}] {title} ({vid})")
    except Exception as e:
        print(f"[TIMEOUT] {title} ({vid})")
