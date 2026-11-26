import subprocess

ytdlp_bin = r"g:\music-player\apps\desktop\src-tauri\binaries\yt-dlp-x86_64-pc-windows-msvc.exe"
cmd = [
    ytdlp_bin,
    "-f", "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio/best",
    "--js-runtimes", "deno",
    "--js-runtimes", "node",
    "--get-url",
    "--no-playlist",
    "--no-warnings",
    "--no-check-certificates",
    "ytsearch1:How Do I Make You Love Me? The Weeknd official audio"
]
print("Running yt-dlp on ytsearch...")
res = subprocess.run(cmd, capture_output=True, text=True)
print("Return code:", res.returncode)
print("STDOUT:", res.stdout[:200])
print("STDERR:", res.stderr[:200])
