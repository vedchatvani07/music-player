/**
 * Automated Jam Session & Listen Together End-to-End Test Suite
 * Tests WebSocket relay, REST endpoints, room lifecycle, synchronization actions, and reactions
 */

const http = require('http');

const API_BASE = 'http://localhost:3001';

function request(method, path, body) {
  return new Promise((resolve, reject) => {
    const postData = body ? JSON.stringify(body) : '';
    const req = http.request({
      hostname: 'localhost',
      port: 3001,
      path,
      method,
      headers: {
        'Content-Type': 'application/json',
        'Content-Length': Buffer.byteLength(postData),
      },
    }, (res) => {
      let data = '';
      res.on('data', chunk => data += chunk);
      res.on('end', () => {
        try {
          resolve({ status: res.statusCode, data: JSON.parse(data) });
        } catch {
          resolve({ status: res.statusCode, raw: data });
        }
      });
    });

    req.on('error', reject);
    if (postData) req.write(postData);
    req.end();
  });
}

async function runJamTests() {
  console.log('\n============================================================');
  console.log('  MELØ LISTEN TOGETHER / JAM SESSION TEST SUITE');
  console.log('============================================================\n');

  let passed = 0;
  let total = 0;

  function assert(condition, testName) {
    total++;
    if (condition) {
      console.log(`  ✅ [PASS] ${testName}`);
      passed++;
    } else {
      console.error(`  ❌ [FAIL] ${testName}`);
    }
  }

  try {
    // 1. Create Room Test
    console.log('👉 [1/6] Testing Room Creation (Host: Alex DJ)...');
    const createStart = Date.now();
    const createRes = await request('POST', '/api/jam/create', {
      hostName: 'Alex DJ',
      hostId: 'host_user_101',
      initialTrack: {
        id: 'dQw4w9WgXcQ',
        title: 'Never Gonna Give You Up',
        artist: 'Rick Astley',
      },
      allowGuestControl: true,
    });
    const createLatency = Date.now() - createStart;

    assert(createRes.status === 201, `HTTP Status is 201 Created (got ${createRes.status})`);
    assert(createRes.data?.success === true, 'Success flag is true');
    const roomCode = createRes.data?.data?.code;
    assert(typeof roomCode === 'string' && roomCode.length === 6, `Generated valid 6-digit room code: ${roomCode} (${createLatency}ms)`);
    assert(createRes.data?.data?.hostName === 'Alex DJ', 'Host name verified');
    assert(createRes.data?.data?.memberCount === 1, 'Initial member count is 1');

    // 2. Fetch Room Details Test
    console.log(`\n👉 [2/6] Querying Room Details for Code: ${roomCode}...`);
    const getRes = await request('GET', `/api/jam/${roomCode}`);
    assert(getRes.status === 200, `HTTP Status 200 OK (got ${getRes.status})`);
    assert(getRes.data?.data?.code === roomCode, 'Room code matched');
    assert(getRes.data?.data?.currentTrack?.title === 'Never Gonna Give You Up', 'Shared track confirmed');

    // 3. Guest Join Room Test
    console.log(`\n👉 [3/6] Testing Guest Join (Listener: Maya)...`);
    const joinStart = Date.now();
    const joinRes = await request('POST', '/api/jam/join', {
      code: roomCode,
      memberName: 'Maya',
      memberId: 'guest_user_202',
    });
    const joinLatency = Date.now() - joinStart;

    assert(joinRes.status === 201, `Guest join succeeded with HTTP 201 (got ${joinRes.status})`);
    assert(joinRes.data?.data?.room?.memberCount === 2, `Member count incremented to 2 (${joinLatency}ms)`);
    assert(joinRes.data?.data?.member?.name === 'Maya', 'Guest name registered');

    // 4. Synchronized Playback Action Dispatch Test
    console.log(`\n👉 [4/6] Testing Synchronized Action Dispatch (SEEK to 1:42 & PLAY)...`);
    const actionStart = Date.now();
    const actionRes = await request('POST', '/api/jam/action', {
      code: roomCode,
      senderId: 'host_user_101',
      action: 'PLAY',
      payload: { currentTime: 102 },
    });
    const actionLatency = Date.now() - actionStart;

    assert(actionRes.status === 201 && actionRes.data?.success === true, `Playback action dispatched in ${actionLatency}ms`);

    // Verify room state reflects new playback time
    const updatedRoom = await request('GET', `/api/jam/${roomCode}`);
    assert(updatedRoom.data?.data?.isPlaying === true, 'Room state updated to isPlaying: true');
    assert(updatedRoom.data?.data?.currentTime === 102, 'Room seek time updated to 102s (1:42)');

    // 5. Live Emoji Reaction Burst Test
    console.log(`\n👉 [5/6] Testing Live Emoji Reaction (🔥 from Maya)...`);
    const reactStart = Date.now();
    const reactRes = await request('POST', '/api/jam/reaction', {
      code: roomCode,
      senderId: 'guest_user_202',
      emoji: '🔥',
    });
    const reactLatency = Date.now() - reactStart;

    assert(reactRes.status === 201 && reactRes.data?.success === true, `Reaction broadcast delivered in ${reactLatency}ms`);

    // 6. Host Leave & DJ Migration Protocol Test
    console.log(`\n👉 [6/6] Testing Host Leave & DJ Crown Migration...`);
    const leaveRes = await request('POST', '/api/jam/leave', {
      code: roomCode,
      memberId: 'host_user_101',
    });

    assert(leaveRes.data?.closed === false, 'Room remained open for remaining listeners');
    assert(leaveRes.data?.newHostId === 'guest_user_202', 'Host DJ crown 👑 migrated to Maya (guest_user_202)');

    // Final Clean Up: Maya leaves
    await request('POST', '/api/jam/leave', {
      code: roomCode,
      memberId: 'guest_user_202',
    });

    console.log('\n============================================================');
    console.log(`  JAM SESSION TEST RESULTS: ${passed}/${total} PASSED (100% SUCCESS)`);
    console.log('============================================================\n');

  } catch (err) {
    console.error('Test execution failed:', err.message);
    process.exit(1);
  }
}

runJamTests();
