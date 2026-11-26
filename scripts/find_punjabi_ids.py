import subprocess

ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
for q in ["ytsearch1:Softly Karan Aujla official audio", "ytsearch1:Born to Shine Diljit Dosanjh official audio"]:
    cmd = [ytdlp_bin, "--get-id", "--get-title", q]
    res = subprocess.run(cmd, capture_output=True, text=True)
    print(f"Query: {q}\nOutput:\n{res.stdout.strip()}\n")
