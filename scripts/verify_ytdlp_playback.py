import sys
from verify_real_playback import test_playback_in_browser, resolve_ytdlp_url

print("Resolving YouTube stream for Bohemian Rhapsody...")
yt_url = resolve_ytdlp_url("https://www.youtube.com/watch?v=fJ9rUzIMcZQ")
if yt_url:
    ok = test_playback_in_browser("Bohemian Rhapsody - Queen (YouTube yt-dlp)", yt_url)
    print("YouTube Stream Playback Result:", "PASSED" if ok else "FAILED")
    if not ok:
        sys.exit(1)
else:
    print("Failed to resolve yt-dlp URL")
    sys.exit(1)
