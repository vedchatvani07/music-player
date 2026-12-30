import { isTauriEnvironment } from './sqliteBridge';
import { useOfflineModeStore } from '../store/useOfflineModeStore';

export interface PoTokenBundle {
  gvsPoToken?: string | null;
  contentPoToken?: string | null;
  visitorData?: string | null;
  source: string;
  mintedAtMs: number;
}

interface JnnChallengePayload {
  interpreterUrl?: string | null;
  interpreterHash?: string | null;
  program: string;
  globalName?: string | null;
  clientExperimentsStateEncrypted?: string | null;
}

const REQUEST_KEY = 'O43z0dpjhgX20SCx4KAo';
const GVS_TTL_MS = 6 * 3600 * 1000;
const CONTENT_TTL_MS = 15 * 60 * 1000;
const FAILURE_COOLDOWN_MS = 60 * 1000;

let cachedGvsToken: { token: string; visitorData?: string; mintedAt: number } | null = null;
const cachedContentTokens = new Map<string, { token: string; mintedAt: number }>();
let gvsMintInFlight: Promise<string | null> | null = null;
const contentMintInFlight = new Map<string, Promise<string | null>>();
let lastFailureAt = 0;

/**
 * Evaluates a BotGuard VM challenge in a short-lived sandboxed hidden iframe inside
 * Desktop's WebView DOM when `/api/jnn/v1/Create` supplies an interpreter URL + program.
 * Degrades cleanly to `null` if blocked, headless, or timed out.
 */
async function evaluateBotGuardProgramInDom(challenge: JnnChallengePayload): Promise<string | null> {
  if (typeof window === 'undefined' || typeof document === 'undefined') return null;
  if (!challenge.program) return null;

  return new Promise<string | null>((resolve) => {
    let settled = false;
    const iframe = document.createElement('iframe');
    iframe.style.position = 'fixed';
    iframe.style.width = '1px';
    iframe.style.height = '1px';
    iframe.style.opacity = '0';
    iframe.style.pointerEvents = 'none';
    iframe.setAttribute('aria-hidden', 'true');
    iframe.setAttribute('sandbox', 'allow-scripts');

    const cleanup = () => {
      window.removeEventListener('message', onMsg);
      if (iframe.parentNode) {
        try {
          iframe.parentNode.removeChild(iframe);
        } catch {}
      }
    };

    const finish = (val: string | null) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      cleanup();
      resolve(val);
    };

    const timer = setTimeout(() => finish(null), 4000);

    const onMsg = (ev: MessageEvent) => {
      if (ev.source !== iframe.contentWindow) return;
      const data = ev.data;
      if (data && data.__meloPoTokenChallenge === true) {
        finish(typeof data.response === 'string' && data.response.length > 0 ? data.response : null);
      }
    };

    window.addEventListener('message', onMsg);

    const safeInterp = challenge.interpreterUrl ? JSON.stringify(challenge.interpreterUrl) : 'null';
    const safeProg = JSON.stringify(challenge.program);
    const globalName = JSON.stringify(challenge.globalName || 'bgChallenge');

    iframe.srcdoc = `<!DOCTYPE html><html><head></head><body><script>
      (function() {
        function send(resp) {
          try { parent.postMessage({ __meloPoTokenChallenge: true, response: resp || null }, '*'); } catch (e) {}
        }
        var interpUrl = ${safeInterp};
        var program = ${safeProg};
        var globalKey = ${globalName};
        function runVm() {
          try {
            var vm = window[globalKey] || window.botguard || null;
            if (vm && typeof vm.invoke === 'function') {
              vm.invoke(function(res) { send(typeof res === 'string' ? res : null); }, true, undefined);
              return;
            }
          } catch (e) {}
          send(null);
        }
        if (interpUrl && /^https:\\/\\//.test(interpUrl)) {
          var s = document.createElement('script');
          s.src = interpUrl;
          s.onload = function() {
            try { eval(program); } catch (e) {}
            runVm();
          };
          s.onerror = function() { send(null); };
          document.head.appendChild(s);
        } else {
          send(null);
        }
      })();
    </script></body></html>`;

    document.body.appendChild(iframe);
  });
}

async function fetchJnnCreate(): Promise<JnnChallengePayload | null> {
  if (isTauriEnvironment()) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      return await invoke<JnnChallengePayload>('fetch_po_jnn_challenge', { requestKey: REQUEST_KEY });
    } catch {
      return null;
    }
  }
  try {
    const res = await fetch('https://www.youtube.com/api/jnn/v1/Create', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        requestKey: REQUEST_KEY,
        context: {
          client: {
            clientName: 'WEB',
            clientVersion: '2.20250101.00.00',
            hl: 'en',
            gl: 'US',
          },
        },
      }),
      signal: AbortSignal.timeout(4000),
    });
    if (!res.ok) return null;
    const json: any = await res.json();
    const program = String(json?.program || '');
    if (!program) return null;
    const interp =
      json?.interpreterUrl?.privateDoNotAccessOrElseTrustedResourceUrlWrappedValue ||
      json?.interpreterUrl?.wrappedValue ||
      (typeof json?.interpreterUrl === 'string' ? json.interpreterUrl : null);
    return {
      interpreterUrl: interp,
      interpreterHash: json?.interpreterHash || null,
      program,
      globalName: json?.globalName || null,
      clientExperimentsStateEncrypted: json?.clientExperimentsStateEncrypted || null,
    };
  } catch {
    return null;
  }
}

async function submitJnnGenerateIt(
  bgResponse: string,
  identifier?: string,
  isContentToken = false,
  visitorData?: string
): Promise<string | null> {
  if (isTauriEnvironment()) {
    try {
      const { invoke } = await import('@tauri-apps/api/core');
      return await invoke<string>('submit_po_integrity_token', {
        requestKey: REQUEST_KEY,
        botguardResponse: bgResponse,
        identifier: identifier || null,
        isContentToken,
        visitorData: visitorData || null,
      });
    } catch {
      return null;
    }
  }
  try {
    const body: any = {
      requestKey: REQUEST_KEY,
      botguardResponse: bgResponse,
    };
    if (identifier) body.identifier = identifier;
    const res = await fetch('https://www.youtube.com/api/jnn/v1/GenerateIT', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(4000),
    });
    if (!res.ok) return null;
    const json: any = await res.json();
    const tok = String(json?.integrityToken || json?.poToken || '').trim();
    return tok || null;
  } catch {
    return null;
  }
}

async function pushTokensToRust(params: {
  gvsPoToken?: string | null;
  contentPoToken?: string | null;
  videoId?: string | null;
  visitorData?: string | null;
}) {
  if (!isTauriEnvironment()) return;
  try {
    const { invoke } = await import('@tauri-apps/api/core');
    await invoke('set_po_token_cache', {
      gvsPoToken: params.gvsPoToken || null,
      contentPoToken: params.contentPoToken || null,
      videoId: params.videoId || null,
      visitorData: params.visitorData || null,
    });
  } catch {}
}

export async function mintGvsPoToken(visitorData?: string): Promise<string | null> {
  if (useOfflineModeStore.getState().effectiveOfflineMode) return null;
  if (cachedGvsToken && Date.now() - cachedGvsToken.mintedAt < GVS_TTL_MS) {
    return cachedGvsToken.token;
  }
  if (Date.now() - lastFailureAt < FAILURE_COOLDOWN_MS) {
    return null;
  }
  if (gvsMintInFlight) return gvsMintInFlight;

  gvsMintInFlight = (async () => {
    try {
      const challenge = await fetchJnnCreate();
      if (!challenge) {
        lastFailureAt = Date.now();
        return null;
      }
      const bgResponse = await evaluateBotGuardProgramInDom(challenge);
      if (!bgResponse) {
        lastFailureAt = Date.now();
        return null;
      }
      const token = await submitJnnGenerateIt(bgResponse, visitorData, false, visitorData);
      if (!token) {
        lastFailureAt = Date.now();
        return null;
      }
      cachedGvsToken = { token, visitorData, mintedAt: Date.now() };
      await pushTokensToRust({ gvsPoToken: token, visitorData });
      return token;
    } catch {
      lastFailureAt = Date.now();
      return null;
    } finally {
      gvsMintInFlight = null;
    }
  })();

  return gvsMintInFlight;
}

export async function mintContentPoToken(videoId: string, visitorData?: string): Promise<string | null> {
  const cleanId = (videoId || '').trim();
  if (!cleanId || useOfflineModeStore.getState().effectiveOfflineMode) return null;

  const existing = cachedContentTokens.get(cleanId);
  if (existing && Date.now() - existing.mintedAt < CONTENT_TTL_MS) {
    return existing.token;
  }
  if (Date.now() - lastFailureAt < FAILURE_COOLDOWN_MS) {
    return null;
  }

  const inflight = contentMintInFlight.get(cleanId);
  if (inflight) return inflight;

  const task = (async () => {
    try {
      const challenge = await fetchJnnCreate();
      if (!challenge) {
        lastFailureAt = Date.now();
        return null;
      }
      const bgResponse = await evaluateBotGuardProgramInDom(challenge);
      if (!bgResponse) {
        lastFailureAt = Date.now();
        return null;
      }
      const token = await submitJnnGenerateIt(bgResponse, cleanId, true, visitorData);
      if (!token) {
        lastFailureAt = Date.now();
        return null;
      }
      if (cachedContentTokens.size > 64) {
        const firstKey = cachedContentTokens.keys().next().value;
        if (firstKey) cachedContentTokens.delete(firstKey);
      }
      cachedContentTokens.set(cleanId, { token, mintedAt: Date.now() });
      await pushTokensToRust({
        contentPoToken: token,
        videoId: cleanId,
        visitorData,
      });
      return token;
    } catch {
      lastFailureAt = Date.now();
      return null;
    } finally {
      contentMintInFlight.delete(cleanId);
    }
  })();

  contentMintInFlight.set(cleanId, task);
  return task;
}

export function clearPoTokenClientCache(): void {
  cachedGvsToken = null;
  cachedContentTokens.clear();
  lastFailureAt = 0;
}

export function warmupDesktopPoTokenSession(): void {
  if (typeof window === 'undefined') return;
  if (useOfflineModeStore.getState().effectiveOfflineMode) return;
  void mintGvsPoToken().catch(() => {});
}
