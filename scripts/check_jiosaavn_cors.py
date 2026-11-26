import urllib.request

req = urllib.request.Request("https://aac.saavncdn.com/120/3083a6dfc35354da2ac27db80196883e_320.mp4", headers={'Range': 'bytes=0-100', 'User-Agent': 'Mozilla/5.0'})
with urllib.request.urlopen(req) as resp:
    print("JioSaavn Response Headers:")
    for k, v in resp.headers.items():
        print(f"  {k}: {v}")
