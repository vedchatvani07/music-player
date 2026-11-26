// Test DirectMusicProvider and search logic for Starboy and How Do I Make You Love Me
const https = require('https');

function fetchJson(url, options = {}) {
  return new Promise((resolve, reject) => {
    const req = https.request(url, options, (res) => {
      let data = '';
      res.on('data', chunk => data += chunk);
      res.on('end', () => {
        try {
          resolve(JSON.parse(data));
        } catch (e) {
          resolve(data);
        }
      });
    });
    req.on('error', reject);
    if (options.body) req.write(options.body);
    req.end();
  });
}

async function testJioSaavn(title, artist, duration) {
  console.log(`\n=== Testing JioSaavn for: "${title}" by "${artist}" (dur: ${duration}s) ===`);
  const query = `${title} ${artist}`.trim();
  const searchUrl = `https://www.jiosaavn.com/api.php?__call=search.getResults&_format=json&_marker=0&api_version=4&ctx=web6dot0&n=5&p=1&q=${encodeURIComponent(query)}`;
  
  const res = await fetchJson(searchUrl, {
    headers: { 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)' }
  });

  const results = res?.results || [];
  console.log(`Found ${results.length} results`);

  for (const firstSong of results) {
    const candTitle = (firstSong?.song || firstSong?.title || '').replace(/&quot;/g, '"').replace(/&#039;/g, "'");
    const candArtist = (
      firstSong?.subtitle ||
      firstSong?.more_info?.music ||
      firstSong?.more_info?.primary_artists ||
      firstSong?.primary_artists ||
      firstSong?.singers ||
      ''
    ).replace(/&quot;/g, '"').replace(/&#039;/g, "'");
    const candDur = parseInt(firstSong?.duration || firstSong?.more_info?.duration || '0', 10);
    const enc = firstSong?.encrypted_media_url || firstSong?.more_info?.encrypted_media_url;

    console.log(`- Candidate: "${candTitle}" | Artist: "${candArtist}" | Dur: ${candDur}s | Enc: ${enc ? enc.slice(0, 20) + '...' : 'NONE'}`);

    if (enc) {
      // Test token generation
      const tokenBody = new URLSearchParams({
        __call: 'song.generateAuthToken',
        _format: 'json',
        bitrate: '320',
        url: enc
      }).toString();

      const tokenRes = await fetchJson('https://www.jiosaavn.com/api.php', {
        method: 'POST',
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)',
          'Content-Type': 'application/x-www-form-urlencoded'
        },
        body: tokenBody
      });

      if (tokenRes?.auth_url) {
        const u = new URL(tokenRes.auth_url);
        const cleanUrl = `https://aac.saavncdn.com${u.pathname}`;
        console.log(`  -> SUCCESS! Resolved 320k CDN URL: ${cleanUrl}`);
        return cleanUrl;
      }
    }
  }
  return null;
}

async function run() {
  await testJioSaavn('Starboy', 'The Weeknd ft. Daft Punk', 230);
  await testJioSaavn('How Do I Make You Love Me?', 'The Weeknd', 214);
  await testJioSaavn('Kesariya', 'Arijit Singh & Pritam', 268);
}

run();
