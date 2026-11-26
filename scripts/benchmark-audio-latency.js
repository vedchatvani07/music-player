/**
 * Audio Stream Loading Time, TTFB, and Fallback Benchmark Suite
 * Measures resolution speed, Time-to-First-Byte (TTFB), throughput, and fallback efficiency
 */

const http = require('http');
const https = require('https');

const API_HOST = 'localhost';
const API_PORT = 3001;

function timedRequest(path, method = 'GET', body = null) {
  return new Promise((resolve) => {
    const start = Date.now();
    let firstByteTime = null;
    let totalBytes = 0;

    const req = http.request(
      {
        hostname: API_HOST,
        port: API_PORT,
        path,
        method,
        headers: {
          'Accept': '*/*',
          'User-Agent': 'Melo-Performance-Benchmarker/1.0',
        },
      },
      (res) => {
        res.on('data', (chunk) => {
          if (firstByteTime === null) {
            firstByteTime = Date.now() - start;
          }
          totalBytes += chunk.length;
        });

        res.on('end', () => {
          const totalDuration = Date.now() - start;
          resolve({
            path,
            statusCode: res.statusCode,
            headers: res.headers,
            ttfbMs: firstByteTime !== null ? firstByteTime : totalDuration,
            totalMs: totalDuration,
            bytesReceived: totalBytes,
            throughputKBps: totalDuration > 0 ? ((totalBytes / 1024) / (totalDuration / 1000)).toFixed(2) : '0.00',
            success: res.statusCode >= 200 && res.statusCode < 400,
          });
        });
      }
    );

    req.on('error', (err) => {
      resolve({
        path,
        statusCode: 0,
        error: err.message,
        ttfbMs: -1,
        totalMs: Date.now() - start,
        bytesReceived: 0,
        success: false,
      });
    });

    req.setTimeout(12000, () => {
      req.destroy();
      resolve({
        path,
        statusCode: 408,
        error: 'Timeout after 12s',
        ttfbMs: -1,
        totalMs: 12000,
        bytesReceived: 0,
        success: false,
      });
    });

    if (body) req.write(body);
    req.end();
  });
}

function parseJson(res) {
  // Utility if we need JSON parsing
  return timedRequest(res);
}

function fetchJson(path) {
  return new Promise((resolve) => {
    const start = Date.now();
    http.get({ hostname: API_HOST, port: API_PORT, path }, (res) => {
      let data = '';
      res.on('data', (chunk) => (data += chunk));
      res.on('end', () => {
        try {
          resolve({
            statusCode: res.statusCode,
            durationMs: Date.now() - start,
            data: JSON.parse(data),
          });
        } catch {
          resolve({
            statusCode: res.statusCode,
            durationMs: Date.now() - start,
            raw: data,
          });
        }
      });
    }).on('error', (err) => {
      resolve({ statusCode: 0, durationMs: Date.now() - start, error: err.message });
    });
  });
}

async function runBenchmarks() {
  console.log('╔════════════════════════════════════════════════════════════════════════════╗');
  console.log('║           MELØ AUDIO PIPELINE & STREAMING PERFORMANCE BENCHMARK            ║');
  console.log('║           Target: Instant Audio Playback & Flawless User Experience        ║');
  console.log('╚════════════════════════════════════════════════════════════════════════════╝\n');

  const benchmarkResults = [];

  // ==========================================
  // PHASE 1: Provider Search Latencies
  // ==========================================
  console.log('─── Phase 1: Search & Metadata Latencies ──────────────────────────────');

  // Test 1.1: JioSaavn Direct Search
  console.log('  Testing JioSaavn search latency ("Arijit Singh")...');
  const jioSearch = await fetchJson('/api/music/jiosaavn/search?q=Arijit+Singh');
  const jioSongCount = jioSearch.data?.data?.length || 0;
  console.log(`    Status: ${jioSearch.statusCode} | Time: ${jioSearch.durationMs}ms | Results: ${jioSongCount} tracks`);
  benchmarkResults.push({
    test: 'JioSaavn Search API',
    durationMs: jioSearch.durationMs,
    status: jioSearch.statusCode === 200 ? 'PASS' : 'WARN',
    metric: `${jioSongCount} tracks found in ${jioSearch.durationMs}ms`,
  });

  // Test 1.2: Internet Archive Classical & Live Search
  console.log('  Testing Internet Archive metadata search ("Beethoven Symphony")...');
  const archiveSearch = await fetchJson('/api/music/archive/search?q=Beethoven+Symphony');
  const archiveCount = archiveSearch.data?.data?.length || 0;
  console.log(`    Status: ${archiveSearch.statusCode} | Time: ${archiveSearch.durationMs}ms | Results: ${archiveCount} recordings`);
  benchmarkResults.push({
    test: 'Internet Archive Search',
    durationMs: archiveSearch.durationMs,
    status: archiveSearch.statusCode === 200 ? 'PASS' : 'WARN',
    metric: `${archiveCount} items found in ${archiveSearch.durationMs}ms`,
  });

  // Test 1.3: iTunes HD Artwork & Metadata Search
  console.log('  Testing iTunes Hi-Res Metadata search ("Blinding Lights")...');
  const itunesSearch = await fetchJson('/api/music/itunes/search?q=Blinding+Lights');
  const itunesCount = itunesSearch.data?.data?.length || 0;
  console.log(`    Status: ${itunesSearch.statusCode} | Time: ${itunesSearch.durationMs}ms | Results: ${itunesCount} tracks`);
  benchmarkResults.push({
    test: 'iTunes Metadata Resolver',
    durationMs: itunesSearch.durationMs,
    status: itunesSearch.statusCode === 200 ? 'PASS' : 'WARN',
    metric: `${itunesCount} matches in ${itunesSearch.durationMs}ms`,
  });

  // Test 1.4: Multi-Provider Unified Search Aggregator
  console.log('  Testing Unified Aggregated Search ("/api/music/search?q=coldplay")...');
  const unifiedSearch = await fetchJson('/api/music/search?q=coldplay');
  const unifiedCount = unifiedSearch.data?.data?.length || 0;
  console.log(`    Status: ${unifiedSearch.statusCode} | Time: ${unifiedSearch.durationMs}ms | Results: ${unifiedCount} tracks`);
  benchmarkResults.push({
    test: 'Unified Aggregator Search',
    durationMs: unifiedSearch.durationMs,
    status: unifiedSearch.statusCode === 200 ? 'PASS' : 'WARN',
    metric: `${unifiedCount} tracks in ${unifiedSearch.durationMs}ms`,
  });

  // ==========================================
  // PHASE 2: Audio Stream TTFB & Throughput
  // ==========================================
  console.log('\n─── Phase 2: Stream Time-to-First-Byte (TTFB) & Audio Throughput ──────');

  // Test 2.1: JioSaavn 320kbps Audio Stream Stream Proxy
  if (jioSongCount > 0) {
    const sampleTrack = jioSearch.data.data[0];
    const streamEndpoint = sampleTrack.audioUrl || `/api/music/proxy/jiosaavn/${sampleTrack.providerTrackId}`;
    console.log(`  Benchmarking JioSaavn Direct Stream TTFB for "${sampleTrack.title}" (${sampleTrack.providerTrackId})...`);
    const jioStream = await timedRequest(streamEndpoint);
    console.log(`    HTTP Status: ${jioStream.statusCode} | TTFB: ${jioStream.ttfbMs}ms | Total: ${jioStream.totalMs}ms | Bytes: ${(jioStream.bytesReceived/1024).toFixed(1)} KB`);
    benchmarkResults.push({
      test: 'JioSaavn 320kbps Stream TTFB',
      durationMs: jioStream.ttfbMs,
      status: jioStream.ttfbMs < 800 ? 'EXCELLENT' : jioStream.ttfbMs < 2000 ? 'GOOD' : 'SLOW',
      metric: `TTFB: ${jioStream.ttfbMs}ms | Rate: ${jioStream.throughputKBps} KB/s`,
    });
  }

  // Test 2.2: Internet Archive Direct Audio Stream
  if (archiveCount > 0) {
    const sampleArchive = archiveSearch.data.data[0];
    const archiveEndpoint = sampleArchive.audioUrl || `/api/music/proxy/archive/${sampleArchive.providerTrackId}`;
    console.log(`  Benchmarking Internet Archive Audio Stream TTFB for "${sampleArchive.title.substring(0, 30)}..." (${sampleArchive.providerTrackId.substring(0, 20)})...`);
    const archiveStream = await timedRequest(archiveEndpoint);
    console.log(`    HTTP Status: ${archiveStream.statusCode} | TTFB: ${archiveStream.ttfbMs}ms | Total: ${archiveStream.totalMs}ms | Bytes: ${(archiveStream.bytesReceived/1024).toFixed(1)} KB`);
    benchmarkResults.push({
      test: 'Archive.org Audio Stream TTFB',
      durationMs: archiveStream.ttfbMs,
      status: archiveStream.statusCode >= 200 && archiveStream.statusCode < 400 ? 'PASS' : 'WARN',
      metric: `TTFB: ${archiveStream.ttfbMs}ms | Status: ${archiveStream.statusCode}`,
    });
  }

  // Test 2.3: YouTube Audio Stream Proxy Pre-check
  console.log('  Testing YouTube Audio Daemon Stream Status...');
  const ytStatus = await fetchJson('/api/music/proxy/youtube/dQw4w9WgXcQ/status');
  console.log(`    Status: ${ytStatus.statusCode} | Response Time: ${ytStatus.durationMs}ms`);
  benchmarkResults.push({
    test: 'YouTube Proxy Daemon Ping',
    durationMs: ytStatus.durationMs,
    status: ytStatus.statusCode === 200 ? 'PASS' : 'WARN',
    metric: `Response: ${ytStatus.durationMs}ms`,
  });

  // ==========================================
  // PHASE 3: Jam Session Sync Latency
  // ==========================================
  console.log('\n─── Phase 3: Jam Session Sync & Real-Time Responsiveness ──────────────');

  // Test 3.1: Ping Jam Server REST state
  const pingStart = Date.now();
  const roomRes = await fetchJson('/api/jam/ROOM_PROBE');
  const probeLatency = Date.now() - pingStart;
  console.log(`  Jam Session Server Round-Trip: ${probeLatency}ms`);
  benchmarkResults.push({
    test: 'Jam Session Relay RTT',
    durationMs: probeLatency,
    status: probeLatency < 50 ? 'EXCELLENT' : 'GOOD',
    metric: `${probeLatency}ms round-trip latency`,
  });

  // ==========================================
  // SUMMARY REPORT
  // ==========================================
  console.log('\n╔════════════════════════════════════════════════════════════════════════════╗');
  console.log('║                     PERFORMANCE BENCHMARK RESULTS MATRIX                   ║');
  console.log('╠══════════════════════════════════╦════════════╦═════════════╦══════════════╣');
  console.log('║ Benchmark Item                   ║ Latency    ║ Status      ║ Details      ║');
  console.log('╠══════════════════════════════════╬════════════╬═════════════╬══════════════╣');

  for (const r of benchmarkResults) {
    const testName = r.test.padEnd(32, ' ');
    const latency = `${r.durationMs}ms`.padEnd(10, ' ');
    const status = r.status.padEnd(11, ' ');
    const details = r.metric.substring(0, 30);
    console.log(`║ ${testName} ║ ${latency} ║ ${status} ║ ${details.padEnd(12, ' ')} ║`);
  }

  console.log('╚══════════════════════════════════╩════════════╩═════════════╩══════════════╝\n');
  console.log('>> Audio Loading Benchmark Completed Successfully.\n');
}

runBenchmarks();
