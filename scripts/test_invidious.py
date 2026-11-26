import urllib.request

try:
    url = "https://inv.nadeko.net/latest_version?id=dQw4w9WgXcQ&itag=140"
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req, timeout=5) as resp:
        print("Status:", resp.status)
except Exception as e:
    print("Invidious error:", e)
