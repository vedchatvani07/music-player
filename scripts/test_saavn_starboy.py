import urllib.request
import urllib.parse
import json

def test_jiosaavn_starboy():
    query = "Starboy The Weeknd"
    url = f"https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=5&p=1&q={urllib.parse.quote(query)}"
    req = urllib.request.Request(url, headers={'User-Agent': 'Mozilla/5.0'})
    with urllib.request.urlopen(req) as resp:
        data = json.loads(resp.read())
        results = data.get('results', [])
        print(f"Starboy results: {len(results)}")
        for r in results[:3]:
            print("Song:", r.get('title'), "Artist:", r.get('more_info',{}).get('singers'), "Duration:", r.get('more_info',{}).get('duration'))

test_jiosaavn_starboy()
