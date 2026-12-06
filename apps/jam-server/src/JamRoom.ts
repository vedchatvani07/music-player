export interface JamTrack {
  id: string;
  providerTrackId?: string;
  title: string;
  artist: string;
  album?: string;
  albumId?: string;
  duration: number;
  thumbnail: string;
  source: string;
}

export interface JamQueueItem {
  queueItemId: string;
  track: JamTrack;
  addedByUserId: string;
  addedByName: string;
  addedAtMs: number;
}

export interface JamMember {
  userId: string;
  displayName: string;
  platform: string;
  isHost: boolean;
  joinedAt: number;
}

interface SocketAttachment {
  userId: string;
  displayName: string;
  platform: string;
  joinedAt: number;
}

export type JamControlMode = 'shared' | 'host-only';

interface PersistedRoomState {
  roomCode: string;
  hostId: string;
  controlMode: JamControlMode;
  sharedControl: boolean;
  track: JamTrack | null;
  isPlaying: boolean;
  positionMs: number;
  updatedAtServerMs: number;
  seqId: number;
  queue: JamQueueItem[];
}

const STORAGE_KEY = 'jam_room_state_v1';

function sanitizeString(val: unknown, fallback = '', maxLen = 200): string {
  if (typeof val !== 'string') return fallback;
  const trimmed = val.trim();
  return trimmed ? trimmed.slice(0, maxLen) : fallback;
}

function validateTrack(raw: unknown): JamTrack | null {
  if (!raw || typeof raw !== 'object') return null;
  const t = raw as Record<string, unknown>;
  const id = sanitizeString(t.id || t.providerTrackId, '', 160);
  const title = sanitizeString(t.title, '', 220);
  const artist = sanitizeString(t.artist, 'Unknown Artist', 220);
  if (!id || !title) return null;

  const durationNum = Number(t.duration);
  const duration = Number.isFinite(durationNum) && durationNum >= 0 ? durationNum : 0;
  const thumbnail = sanitizeString(t.thumbnail || t.albumArt || t.coverUrl, '', 600);
  const source = sanitizeString(t.source || t.provider, 'youtube', 60);

  return {
    id,
    providerTrackId: sanitizeString(t.providerTrackId, id, 160),
    title,
    artist,
    album: sanitizeString(t.album, '', 200),
    albumId: sanitizeString(t.albumId, '', 160),
    duration,
    thumbnail,
    source,
  };
}

export class JamRoom implements DurableObject {
  private ctx: DurableObjectState;
  private stateCache: PersistedRoomState | null = null;

  constructor(ctx: DurableObjectState) {
    this.ctx = ctx;
  }

  private async getState(fallbackCode = ''): Promise<PersistedRoomState> {
    if (this.stateCache) {
      if (fallbackCode && !this.stateCache.roomCode) {
        this.stateCache.roomCode = fallbackCode;
      }
      return this.stateCache;
    }

    const stored = await this.ctx.storage.get<PersistedRoomState>(STORAGE_KEY);
    if (stored) {
      if (!stored.controlMode) {
        stored.controlMode = stored.sharedControl === false ? 'host-only' : 'shared';
      }
      stored.sharedControl = stored.controlMode === 'shared';
      this.stateCache = stored;
      if (fallbackCode && !this.stateCache.roomCode) {
        this.stateCache.roomCode = fallbackCode;
      }
      return this.stateCache;
    }

    this.stateCache = {
      roomCode: fallbackCode,
      hostId: '',
      controlMode: 'shared',
      sharedControl: true,
      track: null,
      isPlaying: false,
      positionMs: 0,
      updatedAtServerMs: Date.now(),
      seqId: 0,
      queue: [],
    };
    return this.stateCache;
  }

  private async saveState(state: PersistedRoomState): Promise<void> {
    this.stateCache = state;
    await this.ctx.storage.put(STORAGE_KEY, state);
  }

  private buildMembersList(hostId: string, excludeSocket?: WebSocket): JamMember[] {
    const map = new Map<string, JamMember>();
    for (const ws of this.ctx.getWebSockets()) {
      if (excludeSocket && ws === excludeSocket) continue;
      const att = ws.deserializeAttachment() as SocketAttachment | null;
      if (!att?.userId) continue;
      map.set(att.userId, {
        userId: att.userId,
        displayName: att.displayName,
        platform: att.platform || 'desktop',
        isHost: att.userId === hostId,
        joinedAt: att.joinedAt || Date.now(),
      });
    }
    return Array.from(map.values());
  }

  private broadcast(payload: unknown, excludeSocket?: WebSocket): void {
    const raw = JSON.stringify(payload);
    for (const ws of this.ctx.getWebSockets()) {
      if (excludeSocket && ws === excludeSocket) continue;
      try {
        ws.send(raw);
      } catch {
        // Closed/broken socket will clean up on webSocketClose/webSocketError
      }
    }
  }

  private sendDirect(ws: WebSocket, payload: unknown): void {
    try {
      ws.send(JSON.stringify(payload));
    } catch {}
  }

  private buildSnapshotPayload(state: PersistedRoomState) {
    return {
      type: 'ROOM_SNAPSHOT',
      roomCode: state.roomCode,
      hostId: state.hostId,
      controlMode: state.controlMode,
      sharedControl: state.sharedControl,
      track: state.track,
      isPlaying: state.isPlaying,
      positionMs: state.positionMs,
      updatedAtServerMs: state.updatedAtServerMs,
      updatedAt: state.updatedAtServerMs,
      seqId: state.seqId,
      queue: state.queue,
      members: this.buildMembersList(state.hostId),
      serverTimeMs: Date.now(),
    };
  }

  async fetch(request: Request): Promise<Response> {
    if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return new Response('Expected WebSocket upgrade', { status: 426 });
    }

    const headerCode = sanitizeString(request.headers.get('X-Jam-Room-Code'), '', 12).toUpperCase();
    const urlPathMatch = new URL(request.url).pathname.match(/\/room\/([^/]+)$/);
    const roomCode = headerCode || (urlPathMatch ? decodeURIComponent(urlPathMatch[1]).toUpperCase() : '');
    await this.getState(roomCode);

    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];

    this.ctx.acceptWebSocket(server);
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (typeof message !== 'string') return;
    let msg: Record<string, unknown>;
    try {
      msg = JSON.parse(message);
    } catch {
      return;
    }

    const type = sanitizeString(msg.type, '', 40);
    if (!type) return;

    if (type === 'PING') {
      this.sendDirect(ws, {
        type: 'PONG',
        clientTimeMs: Number(msg.clientTimeMs) || 0,
        serverTimeMs: Date.now(),
      });
      return;
    }

    const state = await this.getState();

    if (type === 'JOIN') {
      const userId = sanitizeString(msg.userId, '', 80);
      const displayName = sanitizeString(msg.displayName, 'Listener', 50);
      const platform = sanitizeString(msg.platform, 'desktop', 24);
      if (!userId) return;

      // Close older stale sockets belonging to the same userId
      for (const existing of this.ctx.getWebSockets()) {
        if (existing === ws) continue;
        const att = existing.deserializeAttachment() as SocketAttachment | null;
        if (att?.userId === userId) {
          try {
            existing.close(1000, 'Replaced by newer connection');
          } catch {}
        }
      }

      const attachment: SocketAttachment = {
        userId,
        displayName,
        platform,
        joinedAt: Date.now(),
      };
      ws.serializeAttachment(attachment);

      const membersNow = this.buildMembersList(state.hostId);
      const hostStillPresent = state.hostId && membersNow.some((m) => m.userId === state.hostId);
      if (!hostStillPresent) {
        state.hostId = userId;
      }

      await this.saveState(state);

      this.sendDirect(ws, this.buildSnapshotPayload(state));
      this.broadcast(
        {
          type: 'MEMBERS_UPDATE',
          hostId: state.hostId,
          members: this.buildMembersList(state.hostId),
          serverTimeMs: Date.now(),
        },
        ws
      );
      return;
    }

    const sender = ws.deserializeAttachment() as SocketAttachment | null;
    if (!sender?.userId) return;

    const isHost = sender.userId === state.hostId;
    const canMutatePlayback = state.controlMode === 'shared' || state.sharedControl || isHost;

    if (type === 'SET_CONTROL_MODE') {
      if (!isHost) return;
      const nextControlMode: JamControlMode =
        msg.controlMode === 'host-only' || msg.sharedControl === false ? 'host-only' : 'shared';
      state.controlMode = nextControlMode;
      state.sharedControl = nextControlMode === 'shared';
      state.seqId += 1;
      state.updatedAtServerMs = Date.now();
      await this.saveState(state);
      this.broadcast({
        type: 'CONTROL_MODE_UPDATE',
        controlMode: state.controlMode,
        sharedControl: state.sharedControl,
        updatedAtServerMs: state.updatedAtServerMs,
        updatedAt: state.updatedAtServerMs,
        seqId: state.seqId,
        serverTimeMs: Date.now(),
      });
      return;
    }

    if (type === 'REACTION') {
      const emoji = sanitizeString(msg.emoji, '', 12);
      if (!emoji) return;
      this.broadcast({
        type: 'REACTION',
        id: `${Date.now()}_${Math.random().toString(36).slice(2, 7)}`,
        emoji,
        senderId: sender.userId,
        senderName: sender.displayName,
        timestamp: Date.now(),
      });
      return;
    }

    if (!canMutatePlayback) return;

    if (type === 'TRACK_CHANGE') {
      const track = validateTrack(msg.track);
      if (!track) return;
      const posNum = Number(msg.positionMs);
      state.seqId += 1;
      state.track = track;
      state.positionMs = Number.isFinite(posNum) && posNum >= 0 ? Math.round(posNum) : 0;
      state.isPlaying = msg.isPlaying === undefined ? true : Boolean(msg.isPlaying);
      state.updatedAtServerMs = Date.now();
      await this.saveState(state);

      this.broadcast({
        type: 'TRACK_CHANGE',
        track: state.track,
        trackId: state.track.id,
        isPlaying: state.isPlaying,
        positionMs: state.positionMs,
        updatedAtServerMs: state.updatedAtServerMs,
        updatedAt: state.updatedAtServerMs,
        seqId: state.seqId,
        controlMode: state.controlMode,
        sharedControl: state.sharedControl,
        senderId: sender.userId,
        senderName: sender.displayName,
        serverTimeMs: Date.now(),
      });
      return;
    }

    if (type === 'PLAYBACK_STATE') {
      const isHeartbeat = Boolean(msg.heartbeat);
      if (isHeartbeat) {
        const expectedSeq = Number(msg.expectedSeqId);
        if (Number.isFinite(expectedSeq) && expectedSeq < state.seqId) {
          return;
        }
        const msgTrackId = sanitizeString(msg.trackId, '', 160);
        if (msgTrackId && state.track && msgTrackId !== state.track.id) {
          return;
        }
      }

      const posNum = Number(msg.positionMs);
      state.seqId += 1;
      state.isPlaying = Boolean(msg.isPlaying);
      state.positionMs = Number.isFinite(posNum) && posNum >= 0 ? Math.round(posNum) : 0;
      state.updatedAtServerMs = Date.now();
      await this.saveState(state);

      this.broadcast({
        type: 'PLAYBACK_STATE',
        track: state.track,
        isPlaying: state.isPlaying,
        positionMs: state.positionMs,
        trackId: state.track?.id || '',
        heartbeat: isHeartbeat,
        updatedAtServerMs: state.updatedAtServerMs,
        updatedAt: state.updatedAtServerMs,
        seqId: state.seqId,
        controlMode: state.controlMode,
        sharedControl: state.sharedControl,
        senderId: sender.userId,
        senderName: sender.displayName,
        serverTimeMs: Date.now(),
      });
      return;
    }

    if (type === 'QUEUE_ADD') {
      const track = validateTrack(msg.track);
      if (!track) return;
      const item: JamQueueItem = {
        queueItemId: crypto.randomUUID(),
        track,
        addedByUserId: sender.userId,
        addedByName: sender.displayName,
        addedAtMs: Date.now(),
      };
      state.queue = [...state.queue, item].slice(0, 200);
      state.seqId += 1;
      await this.saveState(state);

      this.broadcast({
        type: 'QUEUE_UPDATE',
        queue: state.queue,
        seqId: state.seqId,
        senderId: sender.userId,
        senderName: sender.displayName,
        serverTimeMs: Date.now(),
      });
      return;
    }

    if (type === 'QUEUE_REMOVE') {
      const queueItemId = sanitizeString(msg.queueItemId, '', 80);
      if (!queueItemId) return;
      const nextQueue = state.queue.filter((q) => q.queueItemId !== queueItemId);
      if (nextQueue.length === state.queue.length) return;
      state.queue = nextQueue;
      state.seqId += 1;
      await this.saveState(state);

      this.broadcast({
        type: 'QUEUE_UPDATE',
        queue: state.queue,
        seqId: state.seqId,
        senderId: sender.userId,
        senderName: sender.displayName,
        serverTimeMs: Date.now(),
      });
      return;
    }

    if (type === 'QUEUE_REORDER') {
      const fromIndex = Number(msg.fromIndex);
      const toIndex = Number(msg.toIndex);
      if (
        !Number.isInteger(fromIndex) ||
        !Number.isInteger(toIndex) ||
        fromIndex < 0 ||
        toIndex < 0 ||
        fromIndex >= state.queue.length ||
        toIndex >= state.queue.length ||
        fromIndex === toIndex
      ) {
        return;
      }
      const nextQueue = [...state.queue];
      const [moved] = nextQueue.splice(fromIndex, 1);
      nextQueue.splice(toIndex, 0, moved);
      state.queue = nextQueue;
      state.seqId += 1;
      await this.saveState(state);

      this.broadcast({
        type: 'QUEUE_UPDATE',
        queue: state.queue,
        seqId: state.seqId,
        senderId: sender.userId,
        senderName: sender.displayName,
        serverTimeMs: Date.now(),
      });
      return;
    }

    if (type === 'QUEUE_NEXT') {
      if (state.queue.length === 0) return;
      const [nextItem, ...rest] = state.queue;
      state.queue = rest;
      state.track = nextItem.track;
      state.positionMs = 0;
      state.isPlaying = true;
      state.updatedAtServerMs = Date.now();
      state.seqId += 1;
      await this.saveState(state);

      this.broadcast(this.buildSnapshotPayload(state));
    }
  }

  private async handleDisconnect(ws: WebSocket): Promise<void> {
    const state = await this.getState();
    const remaining = this.buildMembersList(state.hostId, ws);

    if (remaining.length === 0) {
      this.stateCache = null;
      await this.ctx.storage.deleteAll();
      return;
    }

    const att = ws.deserializeAttachment() as SocketAttachment | null;
    if (att?.userId && att.userId === state.hostId) {
      state.hostId = remaining[0].userId;
      await this.saveState(state);
    }

    this.broadcast(
      {
        type: 'MEMBERS_UPDATE',
        hostId: state.hostId,
        members: this.buildMembersList(state.hostId, ws),
        serverTimeMs: Date.now(),
      },
      ws
    );
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    await this.handleDisconnect(ws);
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    await this.handleDisconnect(ws);
  }
}
