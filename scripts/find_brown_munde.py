import subprocess

ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
cmd = [ytdlp_bin, "--get-id", "--get-title", "ytsearch1:Brown Munde AP Dhillon official audio"]
res = subprocess.run(cmd, capture_output=True, text=True, timeout=10)
print("STDOUT:", res.stdout)
print("STDERR:", res.stderr)
