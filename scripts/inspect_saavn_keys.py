import urllib.request
import urllib.parse
import json

query = "Starboy The Weeknd"
url = f"https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=1&p=1&q={urllib.parse.quote(query)}"
req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
with urllib.request.urlopen(req) as resp:
    data = json.loads(resp.read())
    first = data.get('results', [])[0]
    print("Keys in first:", list(first.keys()))
    print("Keys in more_info:", list(first.get('more_info', {}).keys()))
    print("primary_artists:", first.get('more_info', {}).get('primary_artists'), "or root:", first.get('primary_artists'))
    print("singers:", first.get('more_info', {}).get('singers'), "or root:", first.get('singers'))
    print("artist / subtitle:", first.get('subtitle'), "or root:", first.get('artist'))
