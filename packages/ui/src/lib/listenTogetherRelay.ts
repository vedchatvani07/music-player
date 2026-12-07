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
  const canonicalId = (track as any).providerTrackId || track.id || getTrackId(track as Track);
  if (!canonicalId) return null;

  const cover =
    (track as any).thumbnail ||
    (track as any).albumArt ||
    (track as any).coverUrl ||
    '';
  const source = (track as any).source || (track as any).provider || 'youtube';

  return {
    id: String(canonicalId),
    providerTrackId: String(canonicalId),
    title: String(track.title || 'Untitled Track'),
    artist: String(track.artist || 'Unknown Artist'),
    album: String((track as any).album || ''),
    albumId: String((track as any).albumId || ''),
    albumArt: cover,
    coverUrl: cover,
    thumbnail: cover,
    duration: Number(track.duration) || 0,
    provider: source,
    source,
  };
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
    .filter((item) => item && item.queueItemId && item.track)
    .map((item) => ({
      queueItemId: String(item.queueItemId),
      track: {
        id: String(item.track.id || item.track.providerTrackId || ''),
        providerTrackId: String(item.track.providerTrackId || item.track.id || ''),
        title: String(item.track.title || 'Untitled Track'),
        artist: String(item.track.artist || 'Unknown Artist'),
        album: String(item.track.album || ''),
        albumId: String(item.track.albumId || ''),
        albumArt: String(item.track.thumbnail || item.track.albumArt || ''),
        coverUrl: String(item.track.thumbnail || item.track.albumArt || ''),
        thumbnail: String(item.track.thumbnail || item.track.albumArt || ''),
        duration: Number(item.track.duration) || 0,
        provider: String(item.track.source || item.track.provider || 'youtube'),
        source: String(item.track.source || item.track.provider || 'youtube'),
      },
      addedByUserId: String(item.addedByUserId || ''),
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
  private pendingInitialTrack: JamTrack | null = null;
  private pendingInitialAllowGuest = true;
  private latestSeqId = 0;

  private clearTimers() {
    if (this.reconnectTimer) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = null;
    }
    if (this.pingInterval) {
      clearInterval(this.pingInterval);
      this.pingInterval = null;
    }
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

      this.sendRaw({ type: 'PING', clientTimeMs: Date.now() });
      this.pingInterval = setInterval(() => {
        this.sendRaw({ type: 'PING', clientTimeMs: Date.now() });
      }, 20000);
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
        const offsetMs = serverTime - (sent + rtt / 2);
        store.setLatency(Math.round(rtt / 2));
        store.setClockOffsetMs(offsetMs);
        return;
      }

      if (msg.type === 'ROOM_SNAPSHOT') {
        const incomingSeq = Number(msg.seqId) || 0;
        this.latestSeqId = incomingSeq;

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
          this.sendRaw({
            type: 'TRACK_CHANGE',
            track: initTrack,
            isPlaying: true,
          });
          return;
        }
        this.pendingInitialTrack = null;

        if (msg.track) {
          this.dispatchSyncEvent('SYNC_STATE', {
            track: msg.track,
            isPlaying: Boolean(msg.isPlaying),
            positionMs: Number(msg.positionMs) || 0,
            updatedAtServerMs: Number(msg.updatedAtServerMs) || Date.now(),
            seqId: incomingSeq,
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
        const incomingSeq = Number(msg.seqId) || 0;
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
        const incomingSeq = Number(msg.seqId) || 0;
        if (incomingSeq >= this.latestSeqId) {
          this.latestSeqId = incomingSeq;
          store.setSeqId(incomingSeq);
        }
        const prevCount = store.jamQueue.length;
        const nextQueue = mapServerQueue(msg.queue);
        store.setJamQueue(nextQueue);
        if (
          nextQueue.length > prevCount &&
          msg.senderId &&
          msg.senderId !== store.userId
        ) {
          toast.info(`Queued by ${msg.senderName || 'Listener'}`);
        }
        return;
      }

      if (msg.type === 'TRACK_CHANGE') {
        const incomingSeq = Number(msg.seqId) || 0;
        if (incomingSeq > 0 && incomingSeq <= this.latestSeqId) return;
        this.latestSeqId = incomingSeq;
        store.setSeqId(incomingSeq);

        const canonical = buildCanonicalJamTrack(msg.track);
        if (canonical?.id) {
          store.recordJamPlayedTrack(canonical.id);
        }
        store.setPlaybackState(
          Boolean(msg.isPlaying),
          (Number(msg.positionMs) || 0) / 1000,
          canonical
        );
        // Suppress local echo when server echoes back our own mutation
        if (msg.senderId && msg.senderId === store.userId) {
          return;
        }
        this.dispatchSyncEvent(
          'TRACK_CHANGE',
          {
            track: msg.track,
            isPlaying: Boolean(msg.isPlaying),
            positionMs: Number(msg.positionMs) || 0,
            updatedAtServerMs: Number(msg.updatedAtServerMs || msg.updatedAt) || Date.now(),
            seqId: incomingSeq,
            senderId: msg.senderId,
          },
          msg.senderName
        );
        return;
      }

      if (msg.type === 'PLAYBACK_STATE') {
        const incomingSeq = Number(msg.seqId) || 0;
        if (incomingSeq > 0 && incomingSeq <= this.latestSeqId) return;
        this.latestSeqId = incomingSeq;
        store.setSeqId(incomingSeq);

        const canonicalTrack = msg.track ? buildCanonicalJamTrack(msg.track) : undefined;
        store.setPlaybackState(
          Boolean(msg.isPlaying),
          (Number(msg.positionMs) || 0) / 1000,
          canonicalTrack
        );
        // Suppress local echo when server echoes back our own mutation
        if (msg.senderId && msg.senderId === store.userId) {
          return;
        }
        this.dispatchSyncEvent(
          'PLAYBACK_STATE',
          {
            track: msg.track ?? null,
            isPlaying: Boolean(msg.isPlaying),
            positionMs: Number(msg.positionMs) || 0,
            trackId: msg.trackId,
            heartbeat: Boolean(msg.heartbeat),
            updatedAtServerMs: Number(msg.updatedAtServerMs || msg.updatedAt) || Date.now(),
            seqId: incomingSeq,
            senderId: msg.senderId,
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
    toast.success(`Joining Jam room: ${cleanCode}`);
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
  private lastTrackSendId = '';
  private lastTrackSendAt = 0;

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
      this.lastTrackSendId = track.id;
      this.lastTrackSendAt = now;
      store.recordJamPlayedTrack(track.id);
      this.sendRaw({
        type: 'TRACK_CHANGE',
        track,
        isPlaying: payload.isPlaying !== undefined ? Boolean(payload.isPlaying) : true,
        positionMs: Math.max(0, Math.round((Number(payload?.position) || 0) * 1000)),
      });
      return;
    }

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
        : true;

    const dedupeKey = `${action}:${isPlaying}:${payload?.trackId || ''}`;
    const now = Date.now();
    if (
      action !== 'SEEK' &&
      !payload?.heartbeat &&
      dedupeKey === this.lastPlaybackSendKey &&
      now - this.lastPlaybackSendAt < 180
    ) {
      return;
    }
    this.lastPlaybackSendKey = dedupeKey;
    this.lastPlaybackSendAt = now;

    this.sendRaw({
      type: 'PLAYBACK_STATE',
      isPlaying,
      positionMs,
      trackId: payload?.trackId,
      heartbeat: Boolean(payload?.heartbeat),
      expectedSeqId: payload?.expectedSeqId ?? this.latestSeqId,
    });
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
      toast.info('Host-only control is active in this room.');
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
      toast.info('Host-only control is active in this room.');
      return false;
    }
    const canonical = buildCanonicalJamTrack(track);
    if (!canonical) return false;
    const prevLen = store.jamQueue.length;
    const item = this.buildQueueItem(canonical);
    store.setJamQueue([item, ...store.jamQueue]);
    this.sendRaw({ type: 'QUEUE_ADD', track: canonical });
    if (prevLen > 0) {
      this.sendRaw({ type: 'QUEUE_REORDER', fromIndex: prevLen, toIndex: 0 });
    }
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
    toast.info('Left Jam session.');
  }
}

export const listenTogetherRelay = new ListenTogetherRelay();
