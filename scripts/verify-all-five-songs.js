const http = require('http');

async function testSongStream(name, id, title, artist) {
  const qTitle = encodeURIComponent(title);
  const qArtist = encodeURIComponent(artist);
  const url = `http://localhost:3001/music/proxy/youtube/${id}?title=${qTitle}&artist=${qArtist}`;

  console.log(`\n========================================`);
  console.log(`Testing Song: "${name}" (${title} - ${artist})`);
  console.log(`Target: ${url}`);
  console.log(`========================================`);

  const startTime = Date.now();
  return new Promise((resolve) => {
    const req = http.get(url, { headers: { Range: 'bytes=0-65535' } }, (res) => {
      const ttfb = Date.now() - startTime;
      let bytesReceived = 0;

      res.on('data', (chunk) => {
        bytesReceived += chunk.length;
        // After reading first chunk, destroy request so we don't download whole song
        if (bytesReceived >= 65536) {
          req.destroy();
        }
      });

      res.on('close', () => {
        const totalTime = Date.now() - startTime;
        console.log(`Status: ${res.statusCode} ${res.statusMessage}`);
        console.log(`Content-Type: ${res.headers['content-type']}`);
        console.log(`Content-Range: ${res.headers['content-range']}`);
        console.log(`TTFB: ${ttfb}ms | Total Time: ${totalTime}ms`);
        console.log(`Bytes Streamed: ${bytesReceived}`);
        const success = (res.statusCode === 200 || res.statusCode === 206) && bytesReceived > 0;
        console.log(`Result: ${success ? '✅ PASSED (Flawless Stream)' : '❌ FAILED'}`);
        resolve({ name, success, statusCode: res.statusCode, bytesReceived, ttfb });
      });
    });

    req.on('error', (err) => {
      console.error(`Request Error for ${name}:`, err.message);
      resolve({ name, success: false, error: err.message });
    });

    req.setTimeout(12000, () => {
      console.error(`Timeout for ${name}`);
      req.destroy();
      resolve({ name, success: false, error: 'Timeout' });
    });
  });
}

async function runAll() {
  const songs = [
    { name: 'Jugraafiya', id: 'fake_yt_id_jugraafiya', title: 'Jugraafiya', artist: 'Udit Narayan, Shreya Ghoshal' },
    { name: 'Qayde Se', id: 'fake_yt_id_qayde_se', title: 'Qayde Se', artist: 'Arijit Singh' },
    { name: 'Ranjhan', id: 'fake_yt_id_ranjhan', title: 'Ranjhan', artist: 'Sachet-Parampara' },
    { name: 'Perfect', id: 'fake_yt_id_perfect', title: 'Perfect', artist: 'Ed Sheeran' },
    { name: 'Mann Mera', id: 's_GR_TDK07I', title: 'Mann Mera', artist: 'Gajendra Verma' },
  ];

  const results = [];
  for (const s of songs) {
    const r = await testSongStream(s.name, s.id, s.title, s.artist);
    results.push(r);
  }

  console.log('\n\n========================================');
  console.log('FINAL AUDIT SUMMARY:');
  console.log('========================================');
  results.forEach((r) => {
    console.log(`${r.name.padEnd(15)}: ${r.success ? '✅ PASSED' : '❌ FAILED'} (HTTP ${r.statusCode}, ${r.bytesReceived} bytes, TTFB ${r.ttfb}ms)`);
  });

  const allPassed = results.every((r) => r.success);
  console.log(`\nOVERALL: ${allPassed ? '🎉 ALL 5 SONGS STREAMED SUCCESSFULLY!' : '⚠️ SOME SONGS FAILED'}`);
  process.exit(allPassed ? 0 : 1);
}

runAll();
