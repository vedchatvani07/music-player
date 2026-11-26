import { Injectable, Logger } from '@nestjs/common';
import type { WebSocket } from 'ws';

export interface JamMember {
  id: string;
  name: string;
  isHost: boolean;
  avatar?: string;
  joinedAt: number;
}

export interface JamTrack {
  id: string;
  title: string;
  artist: string;
  albumArt?: string;
  duration?: number;
  provider?: string;
  audioUrl?: string;
}

export interface JamRoom {
  code: string;
  hostId: string;
  hostName: string;
  allowGuestControl: boolean;
  createdAt: number;
  currentTrack: JamTrack | null;
  isPlaying: boolean;
  currentTime: number;
  lastSyncTimestamp: number;
  members: Map<string, { member: JamMember; ws?: WebSocket }>;
}

@Injectable()
export class JamService {
  private readonly logger = new Logger(JamService.name);
  private readonly rooms = new Map<string, JamRoom>();

  /**
   * Generates a 6-digit random code, e.g. "849201"
   */
  private generateRoomCode(): string {
    let code = '';
    do {
      code = Math.floor(100000 + Math.random() * 900000).toString();
    } while (this.rooms.has(code));
    return code;
  }

  createRoom(
    hostName: string,
    hostId: string,
    initialTrack?: JamTrack | null,
    allowGuestControl = true,
    ws?: WebSocket,
  ): JamRoom {
    const code = this.generateRoomCode();
    const hostMember: JamMember = {
      id: hostId,
      name: hostName || 'DJ Host',
      isHost: true,
      joinedAt: Date.now(),
    };

    const room: JamRoom = {
      code,
      hostId,
      hostName: hostMember.name,
      allowGuestControl,
      createdAt: Date.now(),
      currentTrack: initialTrack || null,
      isPlaying: false,
      currentTime: 0,
      lastSyncTimestamp: Date.now(),
      members: new Map([[hostId, { member: hostMember, ws }]]),
    };

    this.rooms.set(code, room);
    this.logger.log(`[Listen Together] Created room ${code} by ${hostName} (${hostId})`);
    return room;
  }

  getRoom(code: string): JamRoom | null {
    return this.rooms.get(code) || null;
  }

  joinRoom(
    code: string,
    memberName: string,
    memberId: string,
    ws?: WebSocket,
  ): { room: JamRoom; member: JamMember } | null {
    const room = this.rooms.get(code);
    if (!room) return null;

    const existing = room.members.get(memberId);
    const isHost = room.hostId === memberId;

    const member: JamMember = existing?.member || {
      id: memberId,
      name: memberName || `Listener ${room.members.size + 1}`,
      isHost,
      joinedAt: Date.now(),
    };

    room.members.set(memberId, { member, ws });
    this.logger.log(`[Listen Together] ${member.name} joined room ${code}`);

    // Broadcast member joined event
    this.broadcast(code, {
      type: 'MEMBER_JOINED',
      code,
      member,
      memberCount: room.members.size,
    }, memberId);

    return { room, member };
  }

  attachSocket(code: string, memberId: string, ws: WebSocket) {
    const room = this.rooms.get(code);
    if (!room) return;
    const entry = room.members.get(memberId);
    if (entry) {
      entry.ws = ws;
    }
  }

  leaveRoom(code: string, memberId: string): { closed: boolean; newHostId?: string } {
    const room = this.rooms.get(code);
    if (!room) return { closed: true };

    const memberEntry = room.members.get(memberId);
    room.members.delete(memberId);

    if (room.members.size === 0) {
      this.rooms.delete(code);
      this.logger.log(`[Listen Together] Room ${code} empty, closed.`);
      return { closed: true };
    }

    // If host left, elect the oldest joined member as the new DJ Host
    let newHostId: string | undefined;
    if (room.hostId === memberId) {
      const nextHost = Array.from(room.members.values()).sort(
        (a, b) => a.member.joinedAt - b.member.joinedAt,
      )[0];
      if (nextHost) {
        nextHost.member.isHost = true;
        room.hostId = nextHost.member.id;
        room.hostName = nextHost.member.name;
        newHostId = nextHost.member.id;
        this.logger.log(`[Listen Together] Transferred host in room ${code} to ${nextHost.member.name}`);
      }
    }

    this.broadcast(code, {
      type: 'MEMBER_LEFT',
      code,
      memberId,
      memberName: memberEntry?.member.name,
      newHostId,
      memberCount: room.members.size,
    });

    return { closed: false, newHostId };
  }

  handleAction(
    code: string,
    senderId: string,
    action: string,
    payload: any,
  ): boolean {
    const room = this.rooms.get(code);
    if (!room) return false;

    const senderEntry = room.members.get(senderId);
    if (!senderEntry) return false;

    // Check permissions if guest control is disabled
    if (!room.allowGuestControl && !senderEntry.member.isHost && action !== 'REACTION') {
      this.logger.warn(`[Listen Together] Non-host ${senderId} attempted ${action} in locked room ${code}`);
      return false;
    }

    // Update server-side room playback state
    if (action === 'PLAY') {
      room.isPlaying = true;
      if (payload?.currentTime !== undefined) room.currentTime = payload.currentTime;
      room.lastSyncTimestamp = Date.now();
    } else if (action === 'PAUSE') {
      room.isPlaying = false;
      if (payload?.currentTime !== undefined) room.currentTime = payload.currentTime;
      room.lastSyncTimestamp = Date.now();
    } else if (action === 'SEEK') {
      if (payload?.currentTime !== undefined) room.currentTime = payload.currentTime;
      room.lastSyncTimestamp = Date.now();
    } else if (action === 'TRACK_CHANGE') {
      room.currentTrack = payload?.track || null;
      room.currentTime = 0;
      room.isPlaying = true;
      room.lastSyncTimestamp = Date.now();
    } else if (action === 'SET_GUEST_CONTROL') {
      if (senderEntry.member.isHost) {
        room.allowGuestControl = !!payload?.allowed;
      }
    }

    // Broadcast action to all other listeners
    this.broadcast(code, {
      type: 'ACTION',
      code,
      senderId,
      senderName: senderEntry.member.name,
      action,
      payload,
      roomState: this.serializeRoom(room),
    }, senderId);

    return true;
  }

  handleReaction(code: string, senderId: string, emoji: string) {
    const room = this.rooms.get(code);
    if (!room) return;
    const sender = room.members.get(senderId)?.member.name || 'Friend';

    this.broadcast(code, {
      type: 'REACTION',
      code,
      emoji,
      sender,
      id: Math.random().toString(36).substring(2, 9),
      timestamp: Date.now(),
    });
  }

  broadcast(code: string, data: any, excludeMemberId?: string) {
    const room = this.rooms.get(code);
    if (!room) return;

    const message = JSON.stringify(data);
    for (const [memberId, entry] of room.members.entries()) {
      if (excludeMemberId && memberId === excludeMemberId) continue;
      if (entry.ws && entry.ws.readyState === 1 /* OPEN */) {
        try {
          entry.ws.send(message);
        } catch (e: any) {
          this.logger.debug(`WebSocket send failed for member ${memberId}: ${e.message}`);
        }
      }
    }
  }

  serializeRoom(room: JamRoom) {
    return {
      code: room.code,
      hostId: room.hostId,
      hostName: room.hostName,
      allowGuestControl: room.allowGuestControl,
      createdAt: room.createdAt,
      currentTrack: room.currentTrack,
      isPlaying: room.isPlaying,
      currentTime: room.currentTime,
      lastSyncTimestamp: room.lastSyncTimestamp,
      members: Array.from(room.members.values()).map((e) => e.member),
      memberCount: room.members.size,
    };
  }
}
