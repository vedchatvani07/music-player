import { JamRoom } from './JamRoom';

export { JamRoom };

export interface Env {
  JAM_ROOMS: DurableObjectNamespace;
}

const ROOM_CODE_REGEX = /^[A-Z0-9]{6}$/;

const CORS_HEADERS: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Upgrade',
};

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, '') || '/';

    if (request.method === 'GET' && path === '/health') {
      return new Response(JSON.stringify({ status: 'ok' }), {
        status: 200,
        headers: {
          'Content-Type': 'application/json',
          ...CORS_HEADERS,
        },
      });
    }

    const roomMatch = path.match(/^\/room\/([^/]+)$/);
    if (request.method === 'GET' && roomMatch) {
      const code = decodeURIComponent(roomMatch[1]).toUpperCase();
      if (!ROOM_CODE_REGEX.test(code)) {
        return new Response(JSON.stringify({ error: 'Invalid room code format' }), {
          status: 400,
          headers: { 'Content-Type': 'application/json', ...CORS_HEADERS },
        });
      }

      if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
        return new Response('Expected WebSocket upgrade', {
          status: 426,
          headers: CORS_HEADERS,
        });
      }

      const id = env.JAM_ROOMS.idFromName(code);
      const stub = env.JAM_ROOMS.get(id);
      const forwardHeaders = new Headers(request.headers);
      forwardHeaders.set('X-Jam-Room-Code', code);
      return stub.fetch(new Request(request.url, { headers: forwardHeaders }));
    }

    return new Response('Not found', { status: 404, headers: CORS_HEADERS });
  },
};
