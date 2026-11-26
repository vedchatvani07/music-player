async function testStreamGeneration() {
  const songs = [
    { title: 'Jugraafiya', id: '0v73qcqC' },
    { title: 'Qayde Se', id: 'wIBuFdyw' },
    { title: 'Ranjhan', id: 'gWAQTi9-' },
    { title: 'Perfect', id: '6o8JoQ8b' },
    { title: 'Mann Mera', id: 'E__uooMp' }
  ];

  for (const s of songs) {
    try {
      // 1. Get details
      const detailsUrl = `https://www.jiosaavn.com/api.php?__call=song.getDetails&cc=in&_marker=0&_format=json&pids=${s.id}`;
      const detRes = await fetch(detailsUrl, {
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36'
        }
      });
      const data = await detRes.json();
      const raw = data[s.id] || (data.songs && data.songs[0]);
      if (!raw || !raw.encrypted_media_url) {
        console.log(`[Stream Test] No encrypted_media_url for ${s.title}`);
        continue;
      }

      // 2. Generate Auth Token
      const body = new URLSearchParams({
        __call: 'song.generateAuthToken',
        _format: 'json',
        bitrate: '320',
        url: raw.encrypted_media_url,
      }).toString();

      const tokRes = await fetch('https://www.jiosaavn.com/api.php', {
        method: 'POST',
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
          'Content-Type': 'application/x-www-form-urlencoded'
        },
        body
      });
      const tokData = await tokRes.json();
      const authUrl = tokData.auth_url;
      console.log(`\n[Stream Test] "${s.title}" Auth URL generated:`, authUrl ? 'SUCCESS' : 'FAILED');
      if (authUrl) {
        // Quick HEAD/Range check
        const headRes = await fetch(authUrl, {
          method: 'GET',
          headers: {
            'User-Agent': 'Mozilla/5.0',
            'Range': 'bytes=0-1024'
          }
        });
        console.log(`  Upstream CDN status: ${headRes.status} (Content-Length: ${headRes.headers.get('content-length')})`);
      }
    } catch (e) {
      console.error(`[Stream Test] Error for ${s.title}: ${e.message}`);
    }
  }
}

testStreamGeneration();
