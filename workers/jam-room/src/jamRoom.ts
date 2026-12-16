export interface JamRoomMember {
  id: string;
  name: string;
  isHost: boolean;
  platform?: string;
  joinedAtMs: number;
}

export interface JamRoomQueueItem {
  id: string;
  track: Record<string, unknown>;
  addedBy: string;
  addedByName: string;
  addedAtMs: number;
}

interface SessionSocket {
  ws: WebSocket;
  userId: string;
  displayName: string;
  platform?: string;
  joinedAtMs: number;
}

const MIN_EXECUTE_LEAD_MS = 40;
const MAX_EXECUTE_LEAD_MS = 250;

/**
 * Authoritative Wavelength Room Durable Object.
 * Assigns strictly monotonic `stateVersion` (and matching `seqId` wire alias)
 * on every accepted mutation, stamps `serverNowMs`, clamps `executeAtServerMs`
 * safely to [40ms..250ms] into the future, and broadcasts lean delta frames.
 */
export class JamRoom {
  private sessions = new Map<WebSocket, SessionSocket>();
  private stateVersion = 0;
  private hostId = '';
  private controlMode: 'shared' | 'host-only' = 'shared';
  private currentTrack: Record<string, unknown> | null = null;
  private isPlaying = false;
  private positionMs = 0;
  private updatedAtServerMs = Date.now();
  private queue: JamRoomQueueItem[] = [];
  private roomCode = '';

  constructor(private readonly state?: DurableObjectState) {}

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const segments = url.pathname.split('/').filter(Boolean);
    if (segments[0] === 'room' && segments[1]) {
      this.roomCode = decodeURIComponent(segments[1]).toUpperCase();
    }

    if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') {
      return new Response(
        JSON.stringify({
          ok: true,
          roomCode: this.roomCode,
          stateVersion: this.stateVersion,
          members: this.sessions.size,
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } }
      );
    }

    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];
    this.attachWebSocket(server);
    return new Response(null, { status: 101, webSocket: client });
  }

  /** Exposed cleanly for deterministic unit testing without CF WebSocketPair globals. */
  public attachWebSocket(ws: WebSocket & { accept?: () => void }): void {
    if (typeof ws.accept === 'function') {
      ws.accept();
    }

    ws.addEventListener('message', (event: MessageEvent) => {
      if (typeof event.data !== 'string') return;
      this.handleRawMessage(ws, event.data);
    });

    ws.addEventListener('close', () => {
      this.handleDisconnect(ws);
    });

    ws.addEventListener('error', () => {
      this.handleDisconnect(ws);
    });
  }

  private nextVersion(): number {
    this.stateVersion += 1;
    return this.stateVersion;
  }

  private clampExecuteAtServerMs(
    rawExecuteAt: unknown,
    serverNowMs: number
  ): number | undefined {
    if (typeof rawExecuteAt !== 'number' || !Number.isFinite(rawExecuteAt)) {
      return undefined;
    }
    const lead = rawExecuteAt - serverNowMs;
    if (lead < MIN_EXECUTE_LEAD_MS) {
      return serverNowMs + MIN_EXECUTE_LEAD_MS;
    }
    if (lead > MAX_EXECUTE_LEAD_MS) {
      return serverNowMs + MAX_EXECUTE_LEAD_MS;
    }
    return Math.round(rawExecuteAt);
  }

  private listMembers(): JamRoomMember[] {
    const unique = new Map<string, JamRoomMember>();
    for (const session of this.sessions.values()) {
      if (!session.userId) continue;
      unique.set(session.userId, {
        id: session.userId,
        name: session.displayName,
        isHost: session.userId === this.hostId,
        platform: session.platform,
        joinedAtMs: session.joinedAtMs,
      });
    }
    return Array.from(unique.values());
  }

  private canMutate(userId: string): boolean {
    if (!userId) return false;
    return this.controlMode === 'shared' || userId === this.hostId;
  }

  private estimateLivePositionMs(serverNowMs: number): number {
    if (!this.isPlaying) return Math.max(0, this.positionMs);
    const elapsed = Math.max(0, serverNowMs - this.updatedAtServerMs);
    return Math.max(0, this.positionMs + elapsed);
  }

  private sendTo(ws: WebSocket, payload: Record<string, unknown>): void {
    try {
      ws.send(JSON.stringify(payload));
    } catch {
      this.handleDisconnect(ws);
    }
  }

  private broadcast(payload: Record<string, unknown>): void {
    const encoded = JSON.stringify(payload);
    for (const ws of Array.from(this.sessions.keys())) {
      try {
        ws.send(encoded);
      } catch {
        this.handleDisconnect(ws);
      }
    }
  }

  private handleDisconnect(ws: WebSocket): void {
    const removed = this.sessions.get(ws);
    if (!removed) return;
    this.sessions.delete(ws);

    // Promote oldest connected peer if host disconnected
    if (removed.userId === this.hostId) {
      const stillPresent = Array.from(this.sessions.values()).some(
        (s) => s.userId === removed.userId
      );
      if (!stillPresent) {
        const nextMember = this.listMembers()[0];
        this.hostId = nextMember ? nextMember.id : '';
      }
    }

    if (this.sessions.size > 0) {
      this.broadcast({
        type: 'MEMBERS_UPDATE',
        hostId: this.hostId,
        members: this.listMembers(),
        serverNowMs: Date.now(),
      });
    }
  }

  public handleRawMessage(ws: WebSocket, rawJson: string): void {
    let msg: Record<string, unknown>;
    try {
      msg = JSON.parse(rawJson) as Record<string, unknown>;
    } catch {
      return;
    }
    if (!msg || typeof msg.type !== 'string') return;

    const serverNowMs = Date.now();
    if (msg.type === 'PING') {
      this.sendTo(ws, {
        type: 'PONG',
        clientTimeMs: msg.clientTimeMs ?? serverNowMs,
        serverTimeMs: serverNowMs,
      });
      return;
    }

    if (msg.type === 'JOIN') {
      const userId = String(msg.userId || '').trim();
      if (!userId) return;
      const displayName = String(msg.displayName || 'Listener').trim() || 'Listener';
      const platform =
        typeof msg.platform === 'string' ? msg.platform.trim() : undefined;
      if (!this.hostId) {
        this.hostId = userId;
      }
      this.sessions.set(ws, {
        ws,
        userId,
        displayName,
        platform,
        joinedAtMs: serverNowMs,
      });

      const snapshotVersion = Math.max(1, this.stateVersion);
      if (this.stateVersion === 0) {
        this.stateVersion = 1;
      }

      this.sendTo(ws, {
        type: 'ROOM_SNAPSHOT',
        roomCode: this.roomCode,
        hostId: this.hostId,
        actorId: this.hostId,
        stateSeq: snapshotVersion,
        stateVersion: snapshotVersion,
        seqId: snapshotVersion,
        controlMode: this.controlMode,
        sharedControl: this.controlMode === 'shared',
        members: this.listMembers(),
        queue: this.queue,
        track: this.currentTrack,
        isPlaying: this.isPlaying,
        positionMs: this.estimateLivePositionMs(serverNowMs),
        updatedAtServerMs: serverNowMs,
        serverNowMs,
      });

      this.broadcast({
        type: 'MEMBERS_UPDATE',
        hostId: this.hostId,
        members: this.listMembers(),
        serverNowMs,
      });
      return;
    }

    const session = this.sessions.get(ws);
    if (!session) return;
    const senderId = session.userId;
    const senderName = session.displayName;
    const actionSeq =
      typeof msg.actionSeq === 'number' ? Math.trunc(msg.actionSeq) : undefined;

    if (msg.type === 'SET_CONTROL_MODE') {
      if (senderId !== this.hostId) return;
      const mode =
        msg.controlMode === 'host-only' || msg.sharedControl === false
          ? 'host-only'
          : 'shared';
      this.controlMode = mode;
      const version = this.nextVersion();
      this.broadcast({
        type: 'CONTROL_MODE_UPDATE',
        controlMode: mode,
        sharedControl: mode === 'shared',
        stateSeq: version,
        stateVersion: version,
        seqId: version,
        actorId: senderId,
        senderId,
        serverNowMs,
      });
      return;
    }

    if (msg.type === 'REACTION') {
      this.broadcast({
        type: 'REACTION',
        id: msg.id ?? `${serverNowMs}_${Math.random().toString(36).slice(2, 7)}`,
        emoji: String(msg.emoji || ''),
        senderId,
        senderName,
        timestamp: serverNowMs,
      });
      return;
    }

    if (!this.canMutate(senderId)) return;

    if (msg.type === 'TRACK_CHANGE' && msg.track && typeof msg.track === 'object') {
      this.currentTrack = msg.track as Record<string, unknown>;
      this.isPlaying = msg.isPlaying !== undefined ? Boolean(msg.isPlaying) : true;
      this.positionMs = Math.max(0, Math.round(Number(msg.positionMs) || 0));
      this.updatedAtServerMs = serverNowMs;
      const version = this.nextVersion();
      const executeAtServerMs = this.clampExecuteAtServerMs(
        msg.executeAtServerMs,
        serverNowMs
      );

      this.broadcast({
        type: 'TRACK_CHANGE',
        track: this.currentTrack,
        isPlaying: this.isPlaying,
        positionMs: this.positionMs,
        updatedAtServerMs: serverNowMs,
        serverNowMs,
        executeAtServerMs,
        stateSeq: version,
        stateVersion: version,
        seqId: version,
        actorId: senderId,
        senderId,
        senderName,
        actionSeq,
      });
      return;
    }

    if (msg.type === 'PLAYBACK_STATE' || msg.type === 'SEEK') {
      const isHeartbeat = Boolean(msg.heartbeat);
      const clientVersion =
        typeof msg.stateSeq === 'number'
          ? Math.trunc(msg.stateSeq)
          : typeof msg.stateVersion === 'number'
          ? Math.trunc(msg.stateVersion)
          : typeof msg.expectedSeqId === 'number'
          ? Math.trunc(msg.expectedSeqId)
          : undefined;

      // Drop stale heartbeats emitted before an already-committed pause/track change
      if (isHeartbeat && clientVersion !== undefined && clientVersion < this.stateVersion) {
        return;
      }

      const isExplicitSeek = msg.type === 'SEEK' || Boolean(msg.isSeek);
      const incomingPlaying =
        msg.isPlaying !== undefined ? Boolean(msg.isPlaying) : this.isPlaying;
      const incomingPos = Math.max(0, Math.round(Number(msg.positionMs) || 0));
      this.isPlaying = incomingPlaying;
      this.positionMs = incomingPos;
      this.updatedAtServerMs = serverNowMs;

      const version = isHeartbeat ? this.stateVersion || 1 : this.nextVersion();
      const executeAtServerMs =
        isHeartbeat || isExplicitSeek
          ? undefined
          : this.clampExecuteAtServerMs(msg.executeAtServerMs, serverNowMs);

      this.broadcast({
        type: 'PLAYBACK_STATE',
        isPlaying: this.isPlaying,
        positionMs: this.positionMs,
        trackId: typeof msg.trackId === 'string' ? msg.trackId : undefined,
        isSeek: isExplicitSeek,
        heartbeat: isHeartbeat,
        updatedAtServerMs: serverNowMs,
        serverNowMs,
        executeAtServerMs,
        stateSeq: version,
        stateVersion: version,
        seqId: version,
        actorId: senderId,
        senderId,
        senderName,
        actionSeq,
      });
      return;
    }

    if (msg.type === 'QUEUE_ADD' && msg.track && typeof msg.track === 'object') {
      const item: JamRoomQueueItem = {
        id:
          typeof msg.queueItemId === 'string' && msg.queueItemId
            ? msg.queueItemId
            : `wq_${serverNowMs}_${Math.random().toString(36).slice(2, 7)}`,
        track: msg.track as Record<string, unknown>,
        addedBy: senderId,
        addedByName: senderName,
        addedAtMs: serverNowMs,
      };
      this.queue = msg.atFront ? [item, ...this.queue] : [...this.queue, item];
      const version = this.nextVersion();
      this.broadcast({
        type: 'QUEUE_UPDATE',
        queue: this.queue,
        stateSeq: version,
        stateVersion: version,
        seqId: version,
        actorId: senderId,
        senderId,
        senderName,
        serverNowMs,
      });
      return;
    }

    if (msg.type === 'QUEUE_POP') {
      if (this.queue.length > 0) {
        this.queue = this.queue.slice(1);
      }
      const version = this.nextVersion();
      this.broadcast({
        type: 'QUEUE_UPDATE',
        queue: this.queue,
        stateSeq: version,
        stateVersion: version,
        seqId: version,
        actorId: senderId,
        senderId,
        senderName,
        serverNowMs,
      });
      return;
    }

    if (msg.type === 'QUEUE_REMOVE' && typeof msg.queueItemId === 'string') {
      this.queue = this.queue.filter((q) => q.id !== msg.queueItemId);
      const version = this.nextVersion();
      this.broadcast({
        type: 'QUEUE_UPDATE',
        queue: this.queue,
        stateSeq: version,
        stateVersion: version,
        seqId: version,
        actorId: senderId,
        senderId,
        senderName,
        serverNowMs,
      });
      return;
    }

    if (msg.type === 'QUEUE_REORDER') {
      const from = Math.trunc(Number(msg.fromIndex));
      const to = Math.trunc(Number(msg.toIndex));
      if (
        Number.isInteger(from) &&
        Number.isInteger(to) &&
        from >= 0 &&
        to >= 0 &&
        from < this.queue.length &&
        to < this.queue.length &&
        from !== to
      ) {
        const next = [...this.queue];
        const [moved] = next.splice(from, 1);
        next.splice(to, 0, moved);
        this.queue = next;
        const version = this.nextVersion();
        this.broadcast({
          type: 'QUEUE_UPDATE',
          queue: this.queue,
          stateSeq: version,
          stateVersion: version,
          seqId: version,
          actorId: senderId,
          senderId,
          senderName,
          serverNowMs,
        });
      }
      return;
    }

    if (msg.type === 'QUEUE_CLEAR') {
      this.queue = [];
      const version = this.nextVersion();
      this.broadcast({
        type: 'QUEUE_UPDATE',
        queue: this.queue,
        stateSeq: version,
        stateVersion: version,
        seqId: version,
        actorId: senderId,
        senderId,
        senderName,
        serverNowMs,
      });
    }
  }
}
