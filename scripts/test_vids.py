import urllib.request
import json

def test_innertube_vids():
    vids = ['4NRHQqQn3Xw', 'fJ9rUzIMcZQ', 'dQw4w9WgXcQ']
    c = {
        'clientName': 'ANDROID_VR',
        'clientVersion': '1.61.48',
        'androidSdkVersion': 34,
        'userAgent': 'com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 14; en_US; Quest 3; Build/UP1A.231005.007.A1; Cronet/132.0.6808.3)',
        'osName': 'Android',
        'osVersion': '14',
        'hl': 'en',
        'gl': 'IN'
    }
    for v in vids:
        body = json.dumps({
            'context': {'client': c},
            'videoId': v,
            'contentCheckOk': True,
            'racyCheckOk': True
        }).encode('utf-8')
        req = urllib.request.Request(
            'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
            data=body,
            headers={'User-Agent': c['userAgent'], 'Content-Type': 'application/json'}
        )
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                data = json.loads(r.read())
                formats = data.get('streamingData', {}).get('adaptiveFormats', [])
                audio_formats = [f for f in formats if f.get('mimeType', '').startswith('audio/') and f.get('url')]
                print(f"Video {v}: Status={data.get('playabilityStatus',{}).get('status')}, Direct audio count={len(audio_formats)}")
                if audio_formats:
                    print(f"  Url: {audio_formats[0].get('url')[:80]}...")
        except Exception as e:
            print(f"Video {v} error: {e}")

test_innertube_vids()
