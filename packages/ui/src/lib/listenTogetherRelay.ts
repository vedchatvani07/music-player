import {
  JamMember,
  JamQueueItem,
  JamTrack,
  useListenTogetherStore,
} from '../store/useListenTogetherStore';
import { getTrackId, Track, usePlayerStore } from '../store/usePlayerStore';
import { filterRecommendedTracks } from './recommendationFilter';
import { useUIStore } from '../store/useUIStore';
import { toast } from 'sonner';

// Public Cloudflare Worker endpoint (overrideable in Settings or VITE_JAM_SERVER_URL; zero secrets)
export const DEFAULT_JAM_SERVER_URL =
  (typeof import.meta !== 'undefined' && (import.meta as any).env?.VITE_JAM_SERVER_URL) ||
  'wss://melo-jam.melo-ved.workers.dev';

const ROOM_CODE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const ROOM_CODE_REGEX = /^[A-Z0-9]{6}$/;

export function normalizeJamServerWsUrl(rawUrl?: string | null): string {
  const candidate = (rawUrl || DEFAULT_JAM_SERVER_URL).trim().replace(/\/+$/, '');
  if (candidate.startsWith('https://')) return `wss://${candidate.slice(8)}`;
  if (candidate.startsWith('http://')) return `ws://${candidate.slice(7)}`;
  if (candidate.startsWith('wss://') || candidate.startsWith('ws://')) return candidate;
  return `wss://${candidate}`;
}

export function generateJamRoomCode(): string {
  let code = '';
  for (let i = 0; i < 6; i++) {
    code += ROOM_CODE_ALPHABET[Math.floor(Math.random() * ROOM_CODE_ALPHABET.length)];
  }
  return code;
}

export type JamActionType = 'TRACK_CHANGE' | 'PLAY' | 'PAUSE' | 'SEEK' | 'SYNC_STATE';

export function buildCanonicalJamTrack(track: Track | JamTrack | null | undefined): JamTrack | null {
  if (!track) return null;
  const rawId = String((track as any).videoId || (track as any).providerTrackId || track.id || getTrackId(track as Track)).trim();
  if (!rawId) return null;
  const colonIdx = rawId.indexOf(':');
  const bareId = colonIdx >= 0 ? rawId.slice(colonIdx + 1).trim() : rawId;

  const cover =
    (track as any).thumbnailUrl ||
    (track as any).thumbnail ||
    (track as any).albumArt ||
    (track as any).coverUrl ||
    '';
  const source = (track as any).source || (track as any).provider || 'youtube';
  const isYt = source === 'youtube' || /^[A-Za-z0-9_-]{11}$/.test(bareId);
  const durationSec = Number(track.duration) || 0;

  return {
    id: bareId,
    providerTrackId: bareId,
    ...(isYt && /^[A-Za-z0-9_-]{11}$/.test(bareId) ? { videoId: bareId } : {}),
    title: String(track.title || 'Untitled Track'),
    artist: String(track.artist || 'Unknown Artist'),
    album: String((track as any).album || ''),
    albumId: String((track as any).albumId || ''),
    albumArt: cover,
    coverUrl: cover,
    thumbnail: cover,
    thumbnailUrl: cover,
    duration: durationSec,
    durationMs: durationSec > 0 ? Math.round(durationSec * 1000) : Number((track as any).durationMs) || 0,
    provider: source,
    source,
  } as any;
}

function mapServerMembers(rawMembers: any[], hostId: string): JamMember[] {
  if (!Array.isArray(rawMembers)) return [];
  return rawMembers.map((m) => ({
    id: String(m.userId || m.id || ''),
    name: String(m.displayName || m.name || 'Listener'),
    isHost: Boolean(m.isHost || (hostId && m.userId === hostId)),
    platform: typeof m.platform === 'string' ? m.platform : 'desktop',
    joinedAt: Number(m.joinedAt) || Date.now(),
  }));
}

function mapServerQueue(rawQueue: any[]): JamQueueItem[] {
  if (!Array.isArray(rawQueue)) return [];
  return rawQueue
    .filter((item) => item && (item.queueItemId || item.id) && item.track)
    .map((item) => ({
      queueItemId: String(item.queueItemId || item.id),
      track: {
        id: String(item.track.videoId || item.track.providerTrackId || item.track.id || ''),
        providerTrackId: String(item.track.videoId || item.track.providerTrackId || item.track.id || ''),
        ...(item.track.videoId ? { videoId: String(item.track.videoId) } : {}),
        title: String(item.track.title || 'Untitled Track'),
        artist: String(item.track.artist || 'Unknown Artist'),
        album: String(item.track.album || ''),
        albumId: String(item.track.albumId || ''),
        albumArt: String(item.track.thumbnailUrl || item.track.thumbnail || item.track.albumArt || item.track.coverUrl || ''),
        coverUrl: String(item.track.thumbnailUrl || item.track.thumbnail || item.track.albumArt || item.track.coverUrl || ''),
        thumbnail: String(item.track.thumbnailUrl || item.track.thumbnail || item.track.albumArt || item.track.coverUrl || ''),
        duration: Number(item.track.duration) || (Number(item.track.durationMs) > 0 ? Number(item.track.durationMs) / 1000 : 0),
        provider: String(item.track.source || item.track.provider || 'youtube'),
        source: String(item.track.source || item.track.provider || 'youtube'),
      },
      addedByUserId: String(item.addedByUserId || item.addedBy || ''),
      addedByName: String(item.addedByName || 'Listener'),
      addedAtMs: Number(item.addedAtMs) || Date.now(),
    }));
}

class ListenTogetherRelay {
  private socket: WebSocket | null = null;
  private activeRoomCode: string | null = null;
  private intentionalClose = false;
  private reconnectAttempt = 0;
  private reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  private pingInterval: ReturnType<typeof setInterval> | null = null;
  private pingBurstTimers: Array<ReturnType<typeof setTimeout>> = [];
  private pendingInitialTrack: JamTrack | null = null;
  private pendingInitialAllowGuest = true;
  private latestSeqId = 0;
  private localActionSeq = 0;
  private recentSentActionSeqs = new Set<number>();
  private inPeriodicRecalibration = false;
  private pingBurstSamples: Array<{ rttMs: number; offsetMs: number }> = [];
  private lastPreWarmedJamTrackId: string | null = null;
  private seekCoalesceTimer: ReturnType<typeof setTimeout> | null = null;
  private pendingSeekPayload: { action: JamActionType; payload: any } | null = null;

  private clearTimers() {
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    if (this.pingInterval) {
      clearInterval(this.pingInterval);
      this.pingInterval = null;
    }
    if (this.seekCoalesceTimer) {
      clearTimeout(this.seekCoalesceTimer);
      this.seekCoalesceTimer = null;
      this.pendingSeekPayload = null;
    }
    for (const t of this.pingBurstTimers) {
      clearTimeout(t);
    }
    this.pingBurstTimers = [];
  }

  private preWarmUpcomingJamTrack(track: JamTrack | undefined) {
    if (!track) return;
    const vid = String(track.providerTrackId || track.id || '').trim();
    if (!vid || vid === this.lastPreWarmedJamTrackId) return;
    this.lastPreWarmedJamTrackId = vid;
    const playable = this.toPlayableTrack(track);
    import('../hooks/useAudioPlayer')
      .then(({ warmupStandbyTrack }) => {
        warmupStandbyTrack(playable, { isSoleStandby: false });
      })
      .catch(() => {});
  }

  private sendPingBurst() {
    for (const t of this.pingBurstTimers) {
      clearTimeout(t);
    }
    this.pingBurstTimers = [];
    for (let i = 0; i < 5; i += 1) {
      if (i === 0) {
        this.sendRaw({ type: 'PING', clientTimeMs: Date.now() });
      } else {
        const timer = setTimeout(() => {
          this.sendRaw({ type: 'PING', clientTimeMs: Date.now() });
        }, i * 110);
        this.pingBurstTimers.push(timer);
      }
    }
  }

  private nextActionSeq(): number {
    this.localActionSeq += 1;
    this.recentSentActionSeqs.add(this.localActionSeq);
    if (this.recentSentActionSeqs.size > 64) {
      const oldest = this.recentSentActionSeqs.values().next().value;
      if (oldest !== undefined) this.recentSentActionSeqs.delete(oldest);
    }
    return this.localActionSeq;
  }

  private closeSocket(intentional = true) {
    this.intentionalClose = intentional;
    this.clearTimers();
    if (this.socket) {
      try {
        this.socket.onopen = null;
        this.socket.onmessage = null;
        this.socket.onerror = null;
        this.socket.onclose = null;
        this.socket.close(1000, intentional ? 'Left room' : 'Reconnecting');
      } catch {}
      this.socket = null;
    }
  }

  private sendRaw(payload: unknown): boolean {
    if (!this.socket || this.socket.readyState !== WebSocket.OPEN) {
      return false;
    }
    try {
      this.socket.send(JSON.stringify(payload));
      return true;
    } catch {
      return false;
    }
  }

  private dispatchSyncEvent(action: string, payload: any, senderName?: string) {
    if (typeof window === 'undefined') return;
    window.dispatchEvent(
      new CustomEvent('melo_jam_action', {
        detail: { action, payload, senderName },
      })
    );
  }

  private scheduleReconnect(roomCode: string, userName: string) {
    if (this.intentionalClose) return;
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || store.roomCode !== roomCode) return;

    this.clearTimers();
    const backoffSteps = [500, 1000, 2000, 4000];
    const delay = backoffSteps[Math.min(this.reconnectAttempt, backoffSteps.length - 1)];
    this.reconnectAttempt += 1;

    useListenTogetherStore.getState().setConnecting(true);
    useListenTogetherStore.getState().setConnected(false);

    this.reconnectTimer = setTimeout(() => {
      const current = useListenTogetherStore.getState();
      if (!this.intentionalClose && current.isInRoom && current.roomCode === roomCode) {
        this.openConnection(roomCode, userName);
      }
    }, delay);
  }

  private openConnection(roomCode: string, userName: string) {
    this.closeSocket(false);
    this.intentionalClose = false;
    this.activeRoomCode = roomCode;

    const baseWsUrl = normalizeJamServerWsUrl(useUIStore.getState().jamServerUrl);
    const endpoint = `${baseWsUrl}/room/${encodeURIComponent(roomCode)}`;

    let ws: WebSocket;
    try {
      ws = new WebSocket(endpoint);
    } catch {
      this.scheduleReconnect(roomCode, userName);
      return;
    }
    this.socket = ws;

    ws.onopen = () => {
      if (this.socket !== ws) return;
      this.reconnectAttempt = 0;

      const store = useListenTogetherStore.getState();
      store.setConnected(true);
      store.setConnecting(false);

      this.sendRaw({
        type: 'JOIN',
        userId: store.userId,
        displayName: userName,
        platform: 'desktop',
      });

      this.inPeriodicRecalibration = false;
      this.pingBurstSamples = [];
      this.sendPingBurst();
      this.pingInterval = setInterval(() => {
        this.inPeriodicRecalibration = true;
        this.pingBurstSamples = [];
        this.sendPingBurst();
      }, 30000);
    };

    ws.onmessage = (event) => {
      if (this.socket !== ws || typeof event.data !== 'string') return;
      let msg: any;
      try {
        msg = JSON.parse(event.data);
      } catch {
        return;
      }
      if (!msg?.type) return;

      const store = useListenTogetherStore.getState();

      if (msg.type === 'PONG') {
        const now = Date.now();
        const sent = Number(msg.clientTimeMs) || now;
        const serverTime = Number(msg.serverTimeMs) || now;
        const rtt = Math.max(0, now - sent);
        const sampleOffset = serverTime - (sent + rtt / 2);
        this.pingBurstSamples.push({ rttMs: rtt, offsetMs: sampleOffset });
        if (this.pingBurstSamples.length > 5) {
          this.pingBurstSamples.shift();
        }
        const sortedByRtt = [...this.pingBurstSamples].sort((a, b) => a.rttMs - b.rttMs);
        const keepCount =
          sortedByRtt.length <= 2 ? 1 : sortedByRtt.length >= 5 ? 3 : 2;
        const keptOffsets = sortedByRtt
          .slice(0, keepCount)
          .map((s) => s.offsetMs)
          .sort((a, b) => a - b);
        const mid = Math.floor(keptOffsets.length / 2);
        const medianOffset =
          keptOffsets.length % 2 === 1
            ? keptOffsets[mid]
            : (keptOffsets[mid - 1] + keptOffsets[mid]) / 2;

        const prevOffset = store.clockOffsetMs || 0;
        const nextOffset =
          !this.inPeriodicRecalibration || Math.abs(medianOffset - prevOffset) > 250
            ? medianOffset
            : prevOffset * 0.7 + medianOffset * 0.3;
        store.setLatency(Math.round(sortedByRtt[0].rttMs / 2));
        store.setClockOffsetMs(nextOffset);
        return;
      }

      if (msg.type === 'ROOM_SNAPSHOT') {
        const incomingSeq = Number(msg.stateVersion ?? msg.seqId) || 0;
        if (incomingSeq > this.latestSeqId) {
          this.latestSeqId = incomingSeq;
        } else if (incomingSeq > 0 && this.latestSeqId === 0) {
          this.latestSeqId = incomingSeq;
        }

        const hostId = String(msg.hostId || '');
        const amHost = Boolean(hostId && hostId === store.userId);
        const members = mapServerMembers(msg.members, hostId);
        const hostMember = members.find((m) => m.id === hostId);
        const queue = mapServerQueue(msg.queue);

        const incomingControlMode =
          msg.controlMode === 'host-only'
            ? 'host-only'
            : typeof msg.sharedControl === 'boolean'
            ? msg.sharedControl
              ? 'shared'
              : 'host-only'
            : store.controlMode;

        store.setRoomData({
          roomCode: String(msg.roomCode || roomCode),
          isHost: amHost,
          hostName: hostMember?.name || (amHost ? store.userName : ''),
          hostId,
          controlMode: incomingControlMode,
          allowGuestControl: incomingControlMode === 'shared',
          members,
          jamQueue: queue,
          currentTrack: msg.track ? buildCanonicalJamTrack(msg.track) : null,
          isPlaying: Boolean(msg.isPlaying),
          currentTime: (Number(msg.positionMs) || 0) / 1000,
          seqId: incomingSeq,
          stateVersion: incomingSeq,
        });
        store.setConnecting(false);
        store.setConnected(true);

        // If room creator initiated with a playing song and the fresh room has no track yet, push it immediately
        if (amHost && this.pendingInitialTrack && !msg.track) {
          const initTrack = this.pendingInitialTrack;
          const initAllow = this.pendingInitialAllowGuest;
          this.pendingInitialTrack = null;
          if (!initAllow) {
            this.sendRaw({ type: 'SET_CONTROL_MODE', sharedControl: false });
          }
          const actionSeq = this.nextActionSeq();
          const estServerNow = Date.now() + (store.clockOffsetMs || 0);
          this.sendRaw({
            type: 'TRACK_CHANGE',
            track: initTrack,
            isPlaying: usePlayerStore.getState().isPlaying,
            positionMs: 0,
            actionSeq,
            executeAtServerMs: Math.round(estServerNow + 120),
          });
          return;
        }
        this.pendingInitialTrack = null;

        if (msg.track) {
          this.dispatchSyncEvent('SYNC_STATE', {
            track: msg.track,
            isPlaying: Boolean(msg.isPlaying),
            positionMs: Number(msg.positionMs) || 0,
            updatedAtServerMs: Number(msg.updatedAtServerMs ?? msg.updatedAt) || Date.now(),
            seqId: incomingSeq,
            stateVersion: incomingSeq,
          });
        }
        return;
      }

      if (msg.type === 'MEMBERS_UPDATE') {
        const hostId = String(msg.hostId || '');
        const amHost = Boolean(hostId && hostId === store.userId);
        const members = mapServerMembers(msg.members, hostId);
        const hostMember = members.find((m) => m.id === hostId);
        useListenTogetherStore.setState({
          hostId,
          isHost: amHost,
          hostName: hostMember?.name || store.hostName,
          members,
        });
        return;
      }

      if (msg.type === 'CONTROL_MODE_UPDATE') {
        const shared =
          msg.controlMode !== undefined
            ? msg.controlMode === 'shared'
            : Boolean(msg.sharedControl);
        const incomingSeq = Number(msg.stateSeq ?? msg.stateVersion ?? msg.seqId) || 0;
        if (incomingSeq > 0 && incomingSeq < this.latestSeqId) return;
        if (incomingSeq > this.latestSeqId) {
          this.latestSeqId = incomingSeq;
          store.setSeqId(incomingSeq);
        }
        if (store.allowGuestControl !== shared) {
          store.setAllowGuestControl(shared);
          toast.info(
            shared
              ? 'Everyone can now control playback and queue'
              : 'Host-only control is active'
          );
        }
        return;
      }

      if (msg.type === 'QUEUE_UPDATE') {
        const incomingSeq = Number(msg.stateSeq ?? msg.stateVersion ?? msg.seqId) || 0;
        if (incomingSeq > 0 && incomingSeq < this.latestSeqId) return;
        if (incomingSeq >= this.latestSeqId) {
          this.latestSeqId = incomingSeq;
          store.setSeqId(incomingSeq);
        }
        const prevCount = store.jamQueue.length;
        const nextQueue = mapServerQueue(msg.queue);
        store.setJamQueue(nextQueue);
        if (nextQueue.length > 0) {
          this.preWarmUpcomingJamTrack(nextQueue[0].track);
        }
        const actorId = String(msg.actorId ?? msg.senderId ?? '');
        if (nextQueue.length > prevCount && actorId && actorId !== store.userId) {
          toast.info(`Queued by ${msg.senderName || 'Listener'}`);
        }
        return;
      }

      if (msg.type === 'TRACK_CHANGE') {
        const incomingVersion = Number(msg.stateSeq ?? msg.stateVersion ?? msg.seqId) || 0;
        if (incomingVersion > 0 && incomingVersion < this.latestSeqId) return;
        const actorId = String(msg.actorId ?? msg.senderId ?? '');
        const isSelfEcho = Boolean(actorId && actorId === store.userId);
        if (incomingVersion > this.latestSeqId) {
          this.latestSeqId = incomingVersion;
          store.setStateVersion(incomingVersion);
        }

        const canonical = buildCanonicalJamTrack(msg.track);
        if (canonical?.id) {
          store.recordJamPlayedTrack(canonical.id);
        }
        store.setPlaybackState(
          Boolean(msg.isPlaying),
          (Number(msg.positionMs) || 0) / 1000,
          canonical
        );
        if (isSelfEcho) {
          return;
        }
        this.dispatchSyncEvent(
          'TRACK_CHANGE',
          {
            track: msg.track,
            isPlaying: Boolean(msg.isPlaying),
            positionMs: Number(msg.positionMs) || 0,
            updatedAtServerMs: Number(msg.updatedAtServerMs || msg.updatedAt) || Date.now(),
            executeAtServerMs: typeof msg.executeAtServerMs === 'number' ? msg.executeAtServerMs : undefined,
            seqId: incomingVersion,
            stateSeq: incomingVersion,
            stateVersion: incomingVersion,
            actorId,
            senderId: actorId,
          },
          msg.senderName
        );
        return;
      }

      if (msg.type === 'PLAYBACK_STATE') {
        const incomingVersion = Number(msg.stateSeq ?? msg.stateVersion ?? msg.seqId) || 0;
        const isHeartbeat = Boolean(msg.heartbeat);
        if (incomingVersion > 0 && incomingVersion < this.latestSeqId) return;
        if (!isHeartbeat && incomingVersion > 0 && incomingVersion === this.latestSeqId) {
          return;
        }
        const actorId = String(msg.actorId ?? msg.senderId ?? '');
        const isSelfEcho = Boolean(actorId && actorId === store.userId);
        if (incomingVersion > this.latestSeqId) {
          this.latestSeqId = incomingVersion;
          store.setStateVersion(incomingVersion);
        }

        const canonicalTrack = msg.track ? buildCanonicalJamTrack(msg.track) : undefined;
        store.setPlaybackState(
          Boolean(msg.isPlaying),
          (Number(msg.positionMs) || 0) / 1000,
          canonicalTrack
        );
        if (isSelfEcho) {
          return;
        }
        this.dispatchSyncEvent(
          'PLAYBACK_STATE',
          {
            track: msg.track ?? null,
            isPlaying: Boolean(msg.isPlaying),
            positionMs: Number(msg.positionMs) || 0,
            trackId: msg.trackId,
            isSeek: Boolean(msg.isSeek),
            heartbeat: isHeartbeat,
            updatedAtServerMs: Number(msg.updatedAtServerMs || msg.updatedAt) || Date.now(),
            executeAtServerMs: typeof msg.executeAtServerMs === 'number' ? msg.executeAtServerMs : undefined,
            seqId: incomingVersion,
            stateSeq: incomingVersion,
            stateVersion: incomingVersion,
            actorId,
            senderId: actorId,
          },
          msg.senderName
        );
        return;
      }

      if (msg.type === 'REACTION') {
        if (msg.senderId === store.userId) return;
        store.addReaction({
          id: String(msg.id || Date.now()),
          emoji: String(msg.emoji || ''),
          sender: String(msg.senderName || 'Listener'),
          timestamp: Number(msg.timestamp) || Date.now(),
        });
      }
    };

    ws.onclose = () => {
      if (this.socket !== ws) return;
      this.socket = null;
      this.scheduleReconnect(roomCode, userName);
    };

    ws.onerror = () => {
      // onclose immediately follows or triggers reconnect safely
    };
  }

  async createRoom(
    hostName: string,
    initialTrack?: any,
    allowGuestControl = true
  ): Promise<string | null> {
    const code = generateJamRoomCode();
    const effectiveName = hostName.trim() || 'Listener';
    const store = useListenTogetherStore.getState();
    store.setUserName(effectiveName);

    this.latestSeqId = 0;
    this.pendingInitialTrack = buildCanonicalJamTrack(initialTrack);
    this.pendingInitialAllowGuest = allowGuestControl;

    store.setRoomData({
      roomCode: code,
      isHost: true,
      hostName: effectiveName,
      hostId: store.userId,
      allowGuestControl,
      members: [
        {
          id: store.userId,
          name: effectiveName,
          isHost: true,
          joinedAt: Date.now(),
        },
      ],
      jamQueue: [],
      currentTrack: this.pendingInitialTrack,
    });
    store.setConnecting(true);

    this.openConnection(code, effectiveName);
    return code;
  }

  async joinRoom(code: string, memberName: string): Promise<boolean> {
    const cleanCode = code.trim().toUpperCase().replace(/[^A-Z0-9]/g, '');
    if (!ROOM_CODE_REGEX.test(cleanCode)) {
      toast.error('Please enter a valid 6-character room code.');
      return false;
    }

    const effectiveName = memberName.trim() || 'Listener';
    const store = useListenTogetherStore.getState();
    store.setUserName(effectiveName);

    this.latestSeqId = 0;
    this.pendingInitialTrack = null;

    store.setRoomData({
      roomCode: cleanCode,
      isHost: false,
      hostName: '',
      hostId: '',
      members: [
        {
          id: store.userId,
          name: effectiveName,
          isHost: false,
          joinedAt: Date.now(),
        },
      ],
      jamQueue: [],
    });
    store.setConnecting(true);

    this.openConnection(cleanCode, effectiveName);
    toast.success(`Joining Wavelength: ${cleanCode}`);
    return true;
  }

  setAllowGuestControl(allow: boolean) {
    const store = useListenTogetherStore.getState();
    store.setAllowGuestControl(allow);
    if (!store.isInRoom || !store.isHost) return;
    this.sendRaw({
      type: 'SET_CONTROL_MODE',
      sharedControl: allow,
      controlMode: allow ? 'shared' : 'host-only',
    });
  }

  private lastPlaybackSendKey = '';
  private lastPlaybackSendAt = 0;
  private lastSeekSentAt = 0;
  private lastTrackSendId = '';
  private lastTrackSendAt = 0;

  private dispatchPlaybackActionNow(action: JamActionType, payload: any) {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.roomCode) return;

    const rawPosSec =
      typeof payload?.position === 'number'
        ? payload.position
        : typeof payload?.currentTime === 'number'
        ? payload.currentTime
        : 0;
    const positionMs = Math.max(0, Math.round(rawPosSec * 1000));
    const isPlaying =
      action === 'PLAY'
        ? true
        : action === 'PAUSE'
        ? false
        : typeof payload?.isPlaying === 'boolean'
        ? payload.isPlaying
        : usePlayerStore.getState().isPlaying;

    const isHeartbeat = Boolean(payload?.heartbeat);
    const isSeek = action === 'SEEK' || Boolean(payload?.isSeek);
    const now = Date.now();
    const dedupeKey = `${action}:${isPlaying}:${payload?.trackId || ''}`;
    if (
      !isSeek &&
      !isHeartbeat &&
      dedupeKey === this.lastPlaybackSendKey &&
      now - this.lastPlaybackSendAt < 180
    ) {
      return;
    }
    this.lastPlaybackSendKey = dedupeKey;
    this.lastPlaybackSendAt = now;
    if (isSeek) {
      this.lastSeekSentAt = now;
    }

    const actionSeq = isHeartbeat ? undefined : this.nextActionSeq();
    const estServerNow = now + (store.clockOffsetMs || 0);

    this.sendRaw({
      type: 'PLAYBACK_STATE',
      isPlaying,
      positionMs,
      trackId: payload?.trackId,
      isSeek,
      heartbeat: isHeartbeat,
      stateSeq: store.stateVersion || this.latestSeqId,
      stateVersion: store.stateVersion || this.latestSeqId,
      expectedSeqId: payload?.expectedSeqId ?? this.latestSeqId,
      ...(actionSeq !== undefined
        ? {
            actionSeq,
            executeAtServerMs: Math.round(estServerNow + 120),
          }
        : {}),
    });
  }

  sendAction(action: JamActionType, payload: any) {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.roomCode) return;
    const canControlRoom = store.isHost || store.allowGuestControl || store.controlMode === 'shared';
    if (!canControlRoom) return;

    if (action === 'TRACK_CHANGE' && payload?.track) {
      const track = buildCanonicalJamTrack(payload.track);
      if (!track) return;
      const now = Date.now();
      if (track.id === this.lastTrackSendId && now - this.lastTrackSendAt < 350) {
        return;
      }
      if (this.seekCoalesceTimer) {
        clearTimeout(this.seekCoalesceTimer);
        this.seekCoalesceTimer = null;
        this.pendingSeekPayload = null;
      }
      this.lastTrackSendId = track.id;
      this.lastTrackSendAt = now;
      store.recordJamPlayedTrack(track.id);
      const actionSeq = this.nextActionSeq();
      const estServerNow = now + (store.clockOffsetMs || 0);
      this.sendRaw({
        type: 'TRACK_CHANGE',
        track,
        isPlaying: payload.isPlaying !== undefined ? Boolean(payload.isPlaying) : true,
        positionMs: Math.max(0, Math.round((Number(payload?.position) || 0) * 1000)),
        actionSeq,
        stateSeq: store.stateVersion || this.latestSeqId,
        stateVersion: store.stateVersion || this.latestSeqId,
        executeAtServerMs: Math.round(estServerNow + 120),
      });
      return;
    }

    // Coalesce rapid seeks (150ms throttle + trailing flush) so scrubbing never floods peers
    if (action === 'SEEK' || Boolean(payload?.isSeek)) {
      const now = Date.now();
      this.pendingSeekPayload = { action, payload };
      const elapsed = now - this.lastSeekSentAt;
      if (elapsed >= 150 && !this.seekCoalesceTimer) {
        const current = this.pendingSeekPayload;
        this.pendingSeekPayload = null;
        this.dispatchPlaybackActionNow(current.action, current.payload);
        return;
      }
      if (this.seekCoalesceTimer) {
        clearTimeout(this.seekCoalesceTimer);
      }
      this.seekCoalesceTimer = setTimeout(() => {
        this.seekCoalesceTimer = null;
        const latest = this.pendingSeekPayload;
        this.pendingSeekPayload = null;
        if (latest) {
          this.dispatchPlaybackActionNow(latest.action, latest.payload);
        }
      }, Math.max(25, 150 - Math.min(150, elapsed)));
      return;
    }

    if (this.seekCoalesceTimer) {
      clearTimeout(this.seekCoalesceTimer);
      this.seekCoalesceTimer = null;
      this.pendingSeekPayload = null;
    }
    this.dispatchPlaybackActionNow(action, payload);
  }

  private toPlayableTrack(jamTrack: JamTrack): Track {
    const resolvedId = String(jamTrack.providerTrackId || jamTrack.id || '');
    const cover = jamTrack.albumArt || jamTrack.coverUrl || jamTrack.thumbnail || '';
    return {
      id: resolvedId,
      providerTrackId: resolvedId,
      title: jamTrack.title || 'Untitled Track',
      artist: jamTrack.artist || 'Unknown Artist',
      album: jamTrack.album || '',
      albumId: jamTrack.albumId || '',
      albumArt: cover,
      duration: Number(jamTrack.duration) || 0,
      provider: (jamTrack.source || jamTrack.provider || 'youtube') as any,
      explicit: false,
      isStreamable: true,
      audioUrl: jamTrack.audioUrl,
      streamUrl: jamTrack.streamUrl,
    };
  }

  private buildQueueItem(canonical: JamTrack): JamQueueItem {
    const store = useListenTogetherStore.getState();
    return {
      queueItemId: `jam_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`,
      track: canonical,
      addedByUserId: store.userId,
      addedByName: store.userName || 'Listener',
      addedAtMs: Date.now(),
    };
  }

  addToJamQueue(track: Track | JamTrack): boolean {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.roomCode) return false;
    const canControlRoom = store.isHost || store.allowGuestControl || store.controlMode === 'shared';
    if (!canControlRoom) {
      toast.info('Host-only control is active in this Wavelength room.');
      return false;
    }
    const canonical = buildCanonicalJamTrack(track);
    if (!canonical) return false;
    const item = this.buildQueueItem(canonical);
    store.setJamQueue([...store.jamQueue, item]);
    this.sendRaw({ type: 'QUEUE_ADD', track: canonical });
    return true;
  }

  playNextInJamQueue(track: Track | JamTrack): boolean {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.roomCode) return false;
    const canControlRoom = store.isHost || store.allowGuestControl || store.controlMode === 'shared';
    if (!canControlRoom) {
      toast.info('Host-only control is active in this Wavelength room.');
      return false;
    }
    const canonical = buildCanonicalJamTrack(track);
    if (!canonical) return false;
    const item = this.buildQueueItem(canonical);
    store.setJamQueue([item, ...store.jamQueue]);
    this.sendRaw({
      type: 'QUEUE_ADD',
      track: canonical,
      atFront: true,
      queueItemId: item.queueItemId,
    });
    return true;
  }

  removeFromJamQueue(queueItemId: string): boolean {
    const store = useListenTogetherStore.getState();
    const canControlRoom = store.isHost || store.allowGuestControl || store.controlMode === 'shared';
    if (!store.isInRoom || !canControlRoom) return false;
    store.setJamQueue(store.jamQueue.filter((item) => item.queueItemId !== queueItemId));
    this.sendRaw({ type: 'QUEUE_REMOVE', queueItemId });
    return true;
  }

  reorderJamQueue(fromIndex: number, toIndex: number): boolean {
    const store = useListenTogetherStore.getState();
    const canControlRoom = store.isHost || store.allowGuestControl || store.controlMode === 'shared';
    if (!store.isInRoom || !canControlRoom) return false;
    if (
      fromIndex < 0 ||
      toIndex < 0 ||
      fromIndex >= store.jamQueue.length ||
      toIndex >= store.jamQueue.length ||
      fromIndex === toIndex
    ) {
      return false;
    }
    const nextQueue = [...store.jamQueue];
    const [moved] = nextQueue.splice(fromIndex, 1);
    nextQueue.splice(toIndex, 0, moved);
    store.setJamQueue(nextQueue);
    this.sendRaw({ type: 'QUEUE_REORDER', fromIndex, toIndex });
    return true;
  }

  playFromJamQueue(index = 0): boolean {
    const store = useListenTogetherStore.getState();
    const canControlRoom = store.isHost || store.allowGuestControl || store.controlMode === 'shared';
    if (!store.isInRoom || !canControlRoom) return false;
    if (index < 0 || index >= store.jamQueue.length) return false;

    const targetItem = store.jamQueue[index];
    const remaining = store.jamQueue.filter((_, i) => i !== index);
    store.setJamQueue(remaining);
    this.sendRaw({ type: 'QUEUE_REMOVE', queueItemId: targetItem.queueItemId });

    const canonical = buildCanonicalJamTrack(targetItem.track) || targetItem.track;
    store.recordJamPlayedTrack(canonical.id);
    store.setPlaybackState(true, 0, canonical);

    const playable = this.toPlayableTrack(canonical);
    const player = usePlayerStore.getState();
    player.setCurrentTrack(playable);
    player.setIsPlaying(true);

    this.sendAction('TRACK_CHANGE', {
      track: canonical,
      isPlaying: true,
      position: 0,
    });
    return true;
  }

  playNextFromJamQueue(): boolean {
    return this.playFromJamQueue(0);
  }

  async triggerSmartJamAutoplay(
    seedTrack?: Track | JamTrack | null,
    fetcherOverride?: (seed: Track) => Promise<Track[]>
  ): Promise<boolean> {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.jamAutoplay) return false;

    const rawSeed = seedTrack || store.currentTrack || usePlayerStore.getState().currentTrack;
    if (!rawSeed) {
      usePlayerStore.getState().setIsPlaying(false);
      store.setPlaybackState(false, 0);
      return false;
    }

    const seed = 'provider' in rawSeed ? (rawSeed as Track) : this.toPlayableTrack(rawSeed as JamTrack);
    const seedId = getTrackId(seed);
    if (seedId) {
      store.recordJamPlayedTrack(seedId);
    }

    const freshStore = useListenTogetherStore.getState();
    const excludedIds = new Set<string>([
      ...(seedId ? [seedId] : []),
      ...freshStore.jamHistoryIds,
      ...freshStore.jamQueue.map((q) => String(q.track.providerTrackId || q.track.id || '')).filter(Boolean),
    ]);

    let candidates: Track[] = [];
    try {
      if (fetcherOverride) {
        candidates = await fetcherOverride(seed);
      } else {
        try {
          const { YtMusicProvider } = await import('./providers/YtMusicProvider');
          candidates = await YtMusicProvider.getUpNext(seed, 25);
        } catch {}

        if ((!candidates || candidates.length === 0) && seed.title) {
          try {
            const { sqliteFetchSimilarTracks } = await import('./sqliteBridge');
            candidates = await sqliteFetchSimilarTracks(seed.title, seed.artist || '', 12);
          } catch {}
        }

        if ((!candidates || candidates.length === 0) && seedId) {
          try {
            const { default: api } = await import('./api');
            const res = await api.get(`/recommendations/related?trackId=${encodeURIComponent(seedId)}`);
            if (Array.isArray(res.data)) candidates = res.data;
          } catch {}
        }
      }
    } catch {
      candidates = [];
    }

    const unseen = (candidates || []).filter((t) => {
      const id = getTrackId(t);
      return Boolean(id) && !excludedIds.has(id);
    });
    const filtered = filterRecommendedTracks(unseen, { maxPerArtist: 2, maxPerArtwork: 1 });
    const picked = filtered[0] || unseen[0] || null;

    const latestJam = useListenTogetherStore.getState();
    if (!latestJam.isInRoom || !latestJam.jamAutoplay) {
      return false;
    }

    if (!picked) {
      usePlayerStore.getState().setIsPlaying(false);
      latestJam.setPlaybackState(false, 0);
      return false;
    }

    const canonical = buildCanonicalJamTrack(picked);
    if (!canonical) {
      usePlayerStore.getState().setIsPlaying(false);
      latestJam.setPlaybackState(false, 0);
      return false;
    }

    latestJam.recordJamPlayedTrack(canonical.id);
    latestJam.setPlaybackState(true, 0, canonical);

    const playable = this.toPlayableTrack(canonical);
    const player = usePlayerStore.getState();
    player.setCurrentTrack(playable);
    player.setIsPlaying(true);

    this.sendAction('TRACK_CHANGE', {
      track: canonical,
      isPlaying: true,
      position: 0,
    });
    return true;
  }

  async handleJamTrackEnded(
    fetcherOverride?: (seed: Track) => Promise<Track[]>
  ): Promise<boolean> {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom) return false;

    const finishedTrack = store.currentTrack || usePlayerStore.getState().currentTrack;
    const finishedId = finishedTrack ? getTrackId(finishedTrack as any) : '';
    if (finishedId) {
      store.recordJamPlayedTrack(finishedId);
    }

    // Guests never independently advance personal queue or pop Jam Queue; wait for Host sync event
    if (!store.isHost) {
      usePlayerStore.getState().setIsPlaying(false);
      return true;
    }

    if (store.jamQueue.length > 0) {
      return this.playFromJamQueue(0);
    }

    if (store.jamAutoplay) {
      return this.triggerSmartJamAutoplay(finishedTrack, fetcherOverride);
    }

    usePlayerStore.getState().setIsPlaying(false);
    store.setPlaybackState(false, 0);
    return true;
  }

  sendReaction(emoji: string) {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.roomCode) return;

    const id = `${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
    this.sendRaw({ type: 'REACTION', emoji });

    store.addReaction({
      id,
      emoji,
      sender: store.userName,
      timestamp: Date.now(),
    });
  }

  leaveRoom() {
    this.activeRoomCode = null;
    this.pendingInitialTrack = null;
    this.latestSeqId = 0;
    this.closeSocket(true);
    useListenTogetherStore.getState().leaveRoom();
    toast.info('Left Wavelength.');
  }
}

export const listenTogetherRelay = new ListenTogetherRelay();
