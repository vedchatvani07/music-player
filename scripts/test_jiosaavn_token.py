import urllib.request
import urllib.parse
import json

def test_jiosaavn_auth_token():
    enc = "ID2ieOjCrwfgWvL5sXl4B1ImC5QfbsDy3G4CtCRLbKW82jMX59xqIhiLYQ6zZDULzwV+ID+rl9+E4FyQ7EGjNxw7tS9a8Gtq"
    data = urllib.parse.urlencode({
        '__call': 'song.generateAuthToken',
        '_format': 'json',
        'bitrate': '320',
        'url': enc
    }).encode('utf-8')
    req = urllib.request.Request(
        'https://www.jiosaavn.com/api.php',
        data=data,
        headers={
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
            'Content-Type': 'application/x-www-form-urlencoded'
        }
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            raw = resp.read().decode('utf-8')
            print("generateAuthToken raw response:", raw[:300])
            token_data = json.loads(raw)
            auth_url = token_data.get('auth_url')
            print("auth_url:", auth_url)
            if auth_url:
                parsed = urllib.parse.urlparse(auth_url)
                clean_url = f"https://aac.saavncdn.com{parsed.path}"
                print("clean_url:", clean_url)

                # Test auth_url with HEAD
                try:
                    r1 = urllib.request.Request(auth_url, headers={'User-Agent': 'Mozilla/5.0', 'Range': 'bytes=0-1024'})
                    with urllib.request.urlopen(r1, timeout=5) as resp1:
                        print(f"auth_url HTTP Status: {resp1.status}, Content-Type: {resp1.headers.get('Content-Type')}")
                except Exception as e:
                    print(f"auth_url HTTP Error: {e}")

                # Test clean_url with HEAD
                try:
                    r2 = urllib.request.Request(clean_url, headers={'User-Agent': 'Mozilla/5.0', 'Range': 'bytes=0-1024'})
                    with urllib.request.urlopen(r2, timeout=5) as resp2:
                        print(f"clean_url HTTP Status: {resp2.status}, Content-Type: {resp2.headers.get('Content-Type')}")
                except Exception as e:
                    print(f"clean_url HTTP Error: {e}")
    except Exception as e:
        print("generateAuthToken error:", e)

test_jiosaavn_auth_token()
