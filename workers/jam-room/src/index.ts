import { handleAuthRequest } from './auth';
import { handleBlendRequest, handleCollabRequest } from './collabBlend';
import { JamRoom } from './jamRoom';
import { handleSyncRequest } from './sync';
import { CORS_HEADERS, Env, jsonResponse } from './types';

export { JamRoom };

export default {
  async fetch(
    request: Request,
    env: Env,
    ctx?: ExecutionContext
  ): Promise<Response> {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const pathname = url.pathname;

    if (pathname === '/' || pathname === '/health') {
      return jsonResponse({ ok: true, service: 'melo-wavelength-sync' }, 200);
    }

    // 1. Auth routes (/api/auth/*)
    const authRes = await handleAuthRequest(request, env, pathname, ctx);
    if (authRes) return authRes;

    // 2. Packed-bucket LWW Sync routes (/api/sync or /sync)
    const syncRes = await handleSyncRequest(request, env, pathname);
    if (syncRes) return syncRes;

    // 2b. Collaborative Playlists & Friend Blend routes
    const collabRes = await handleCollabRequest(request, env, pathname);
    if (collabRes) return collabRes;

    const blendRes = await handleBlendRequest(request, env, pathname);
    if (blendRes) return blendRes;

    // 3. Wavelength Durable Object room routes (/room/:code)
    const roomMatch = pathname.match(/^\/room\/([A-Za-z0-9_-]{4,16})$/);
    if (roomMatch) {
      const code = roomMatch[1].toUpperCase();
      const id = env.JAM_ROOM.idFromName(code);
      const stub = env.JAM_ROOM.get(id);
      return stub.fetch(request);
    }

    return jsonResponse({ error: 'Not found.' }, 404);
  },
};
