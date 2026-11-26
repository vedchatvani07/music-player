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
    "https://www.youtube.com/watch?v=fJ9rUzIMcZQ"
]
print("Running yt-dlp with --js-runtimes deno node...")
res = subprocess.run(cmd, capture_output=True, text=True)
print("Return code:", res.returncode)
print("STDOUT:", res.stdout[:200])
print("STDERR:", res.stderr[:200])
