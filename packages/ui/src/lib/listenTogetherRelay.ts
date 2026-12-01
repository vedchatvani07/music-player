import { joinRoom, Room } from 'trystero';
import { useListenTogetherStore, JamMember, JamTrack } from '../store/useListenTogetherStore';
import { usePlayerStore, Track, getTrackId } from '../store/usePlayerStore';
import { getCurrentAudioTime } from '../hooks/useAudioPlayer';
import { toast } from 'sonner';

const APP_ID = 'melo-music-jam-v1';

export type JamActionType =
  | 'TRACK_CHANGE'
  | 'PLAY'
  | 'PAUSE'
  | 'SEEK'
  | 'SYNC_STATE'
  | 'ROOM_SETTINGS';

interface JamActionPacket {
  type: JamActionType;
  payload: any;
  senderId: string;
  senderName: string;
  seq: number;
  updatedAt: number;
}

interface PresencePacket {
  userId: string;
  userName: string;
  isHost: boolean;
  joinedAt: number;
}

interface ReactionPacket {
  id: string;
  emoji: string;
  userName: string;
  senderId: string;
  timestamp: number;
}

export function buildCanonicalJamTrack(track: Track | null | undefined): JamTrack | null {
  if (!track) return null;
  const canonicalId = getTrackId(track);
  const rawAudio = (track as any).streamUrl || track.audioUrl || '';
  const cleanAudioUrl = rawAudio.includes('googlevideo.com') ? undefined : (rawAudio || undefined);
  const cover = track.albumArt || (track as any).coverUrl || '';

  return {
    id: canonicalId,
    providerTrackId: track.providerTrackId || canonicalId,
    title: track.title,
    artist: track.artist,
    album: (track as any).album || '',
    albumId: (track as any).albumId || '',
    albumArt: cover,
    coverUrl: cover,
    duration: Number(track.duration) || 0,
    provider: track.provider || 'youtube',
    audioUrl: cleanAudioUrl,
    streamUrl: cleanAudioUrl,
  };
}

class ListenTogetherRelay {
  private room: Room | null = null;
  private peerToUser = new Map<string, string>();
  private sendJamActionFn: ((data: JamActionPacket, options?: { target?: string }) => Promise<void>) | null = null;
  private sendPresenceFn: ((data: PresencePacket, options?: { target?: string }) => Promise<void>) | null = null;
  private sendReactionFn: ((data: ReactionPacket, options?: { target?: string }) => Promise<void>) | null = null;
  private pingInterval: ReturnType<typeof setInterval> | null = null;
  private localSeq = 0;
  private lastKnownUpdatedAt = 0;

  private nextSeq(): number {
    this.localSeq += 1;
    return this.localSeq;
  }

  private teardownRoom() {
    if (this.pingInterval) {
      clearInterval(this.pingInterval);
      this.pingInterval = null;
    }
    this.peerToUser.clear();
    this.sendJamActionFn = null;
    this.sendPresenceFn = null;
    this.sendReactionFn = null;
    this.localSeq = 0;
    this.lastKnownUpdatedAt = 0;
    if (this.room) {
      try {
        this.room.leave().catch(() => {});
      } catch {}
      this.room = null;
    }
  }

  private connectToRoom(
    roomCode: string,
    isHost: boolean,
    userName: string,
    initialTrack?: any,
    allowGuestControl = true,
  ) {
    this.teardownRoom();

    const store = useListenTogetherStore.getState();
    const userId = store.userId;
    const joinedAt = Date.now();

    const room = joinRoom({ appId: APP_ID }, roomCode);
    this.room = room;

    const jamAction = room.makeAction<JamActionPacket>('jamAction');
    const presence = room.makeAction<PresencePacket>('presence');
    const reaction = room.makeAction<ReactionPacket>('reaction');

    this.sendJamActionFn = (data, options) => jamAction.send(data, options);
    this.sendPresenceFn = (data, options) => presence.send(data, options);
    this.sendReactionFn = (data, options) => reaction.send(data, options);

    const selfMember: JamMember = {
      id: userId,
      name: userName,
      isHost,
      joinedAt,
    };

    store.setRoomData({
      roomCode,
      isHost,
      hostName: isHost ? userName : '',
      hostId: isHost ? userId : '',
      allowGuestControl,
      members: [selfMember],
      currentTrack: initialTrack !== undefined ? initialTrack : store.currentTrack,
    });
    store.setConnected(true);

    // Handle incoming jam playback actions
    jamAction.onMessage((data) => {
      const currentStore = useListenTogetherStore.getState();
      if (data.senderId === currentStore.userId) return;

      // Enforce Host-Only permission if allowGuestControl is OFF (only Host may dispatch playback changes)
      const senderIsHost = data.senderId === currentStore.hostId;
      if (
        !currentStore.allowGuestControl &&
        !senderIsHost &&
        data.type !== 'ROOM_SETTINGS'
      ) {
        return;
      }

      // Handle room settings updates directly
      if (data.type === 'ROOM_SETTINGS' && typeof data.payload?.allowGuestControl === 'boolean') {
        if (senderIsHost || !currentStore.hostId) {
          const nextAllow = data.payload.allowGuestControl;
          if (currentStore.allowGuestControl !== nextAllow) {
            currentStore.setAllowGuestControl(nextAllow);
            toast.info(
              nextAllow
                ? 'Equal Control enabled: everyone can play, pause, seek & switch tracks'
                : 'Host-Only Control enabled'
            );
          }
        }
        return;
      }

      // Drop stale SYNC_STATE heartbeats if a newer mutation was already applied
      const packetTs = typeof data.updatedAt === 'number' ? data.updatedAt : Date.now();
      if (data.type === 'SYNC_STATE' && packetTs < this.lastKnownUpdatedAt) {
        return;
      }
      if (packetTs > this.lastKnownUpdatedAt) {
        this.lastKnownUpdatedAt = packetTs;
      }

      window.dispatchEvent(
        new CustomEvent('melo_jam_action', {
          detail: {
            action: data.type,
            payload: data.payload,
            senderId: data.senderId,
            senderName: data.senderName,
            seq: data.seq,
            updatedAt: packetTs,
          },
        }),
      );
    });

    // Handle incoming member presence
    presence.onMessage((member, { peerId }) => {
      const currentStore = useListenTogetherStore.getState();
      this.peerToUser.set(peerId, member.userId);

      const alreadyPresent = currentStore.members.some((m) => m.id === member.userId);
      currentStore.addMember({
        id: member.userId,
        name: member.userName,
        isHost: member.isHost,
        joinedAt: member.joinedAt,
      });

      if (member.isHost && !currentStore.isHost) {
        useListenTogetherStore.setState({
          hostName: member.userName,
          hostId: member.userId,
        });
      }

      if (!alreadyPresent && member.userId !== currentStore.userId) {
        toast.info(`${member.userName} joined the jam!`);
      }
    });

    // Handle incoming emoji reactions
    reaction.onMessage((data) => {
      const currentStore = useListenTogetherStore.getState();
      if (data.senderId === currentStore.userId) return;
      currentStore.addReaction({
        id: data.id || Math.random().toString(),
        emoji: data.emoji,
        sender: data.userName,
        timestamp: data.timestamp || Date.now(),
      });
    });

    // Peer join: exchange presence and, if host, send immediate ROOM_SETTINGS + SYNC_STATE
    room.onPeerJoin(({ peerId }) => {
      const currentStore = useListenTogetherStore.getState();
      presence
        .send(
          {
            userId: currentStore.userId,
            userName: currentStore.userName,
            isHost: currentStore.isHost,
            joinedAt,
          },
          { target: peerId },
        )
        .catch(() => {});

      if (currentStore.isHost) {
        const now = Date.now();
        jamAction
          .send(
            {
              type: 'ROOM_SETTINGS',
              senderId: currentStore.userId,
              senderName: currentStore.userName,
              seq: this.nextSeq(),
              updatedAt: now,
              payload: {
                allowGuestControl: currentStore.allowGuestControl,
              },
            },
            { target: peerId },
          )
          .catch(() => {});

        const player = usePlayerStore.getState();
        const canonicalTrack = buildCanonicalJamTrack(player.currentTrack);

        jamAction
          .send(
            {
              type: 'SYNC_STATE',
              senderId: currentStore.userId,
              senderName: currentStore.userName,
              seq: this.nextSeq(),
              updatedAt: now,
              payload: {
                isPlaying: player.isPlaying,
                currentTime: getCurrentAudioTime(),
                position: getCurrentAudioTime(),
                trackId: canonicalTrack?.id,
                track: canonicalTrack,
                timestamp: now,
              },
            },
            { target: peerId },
          )
          .catch(() => {});
      }

      // Measure initial P2P latency
      room
        .ping(peerId)
        .then((ms) => {
          if (typeof ms === 'number' && !isNaN(ms)) {
            useListenTogetherStore.getState().setLatency(Math.round(ms));
          }
        })
        .catch(() => {});
    });

    // Peer leave: remove from live member list
    room.onPeerLeave(({ peerId }) => {
      const leftUserId = this.peerToUser.get(peerId);
      this.peerToUser.delete(peerId);
      if (leftUserId) {
        const currentStore = useListenTogetherStore.getState();
        const leftMember = currentStore.members.find((m) => m.id === leftUserId);
        currentStore.removeMember(leftUserId);
        if (leftMember) {
          toast.info(`${leftMember.name} left the jam.`);
        }
      }
    });

    // Periodic P2P ping latency check
    this.pingInterval = setInterval(() => {
      if (!this.room) return;
      const peerIds = Object.keys(this.room.getPeers());
      if (peerIds.length > 0) {
        this.room
          .ping(peerIds[0])
          .then((ms) => {
            if (typeof ms === 'number' && !isNaN(ms)) {
              useListenTogetherStore.getState().setLatency(Math.round(ms));
            }
          })
          .catch(() => {});
      }
    }, 10000);
  }

  async createRoom(
    hostName: string,
    initialTrack?: any,
    allowGuestControl = true,
  ): Promise<string | null> {
    const code = Math.floor(100000 + Math.random() * 900000).toString();
    const effectiveName = hostName.trim() || 'Listener';
    useListenTogetherStore.getState().setUserName(effectiveName);
    this.connectToRoom(code, true, effectiveName, initialTrack, allowGuestControl);
    return code;
  }

  async joinRoom(code: string, memberName: string): Promise<boolean> {
    const cleanCode = code.trim().replace(/[^0-9]/g, '');
    if (cleanCode.length < 6) {
      toast.error('Please enter a valid 6-digit room code.');
      return false;
    }

    const effectiveName = memberName.trim() || 'Listener';
    useListenTogetherStore.getState().setUserName(effectiveName);
    this.connectToRoom(cleanCode, false, effectiveName);
    toast.success(`Joined Jam room: ${cleanCode}`);
    return true;
  }

  setAllowGuestControl(allow: boolean) {
    const store = useListenTogetherStore.getState();
    store.setAllowGuestControl(allow);
    if (!store.isInRoom || !store.isHost || !this.sendJamActionFn) return;

    const now = Date.now();
    this.sendJamActionFn({
      type: 'ROOM_SETTINGS',
      payload: { allowGuestControl: allow },
      senderId: store.userId,
      senderName: store.userName,
      seq: this.nextSeq(),
      updatedAt: now,
    }).catch(() => {});
  }

  sendAction(action: JamActionType, payload: any) {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.roomCode || !this.sendJamActionFn) return;

    // Permission check: only Host or anyone when allowGuestControl is true
    if (!store.isHost && !store.allowGuestControl && action !== 'ROOM_SETTINGS') {
      return;
    }

    const now = Date.now();
    this.lastKnownUpdatedAt = Math.max(this.lastKnownUpdatedAt, now);

    this.sendJamActionFn({
      type: action,
      payload,
      senderId: store.userId,
      senderName: store.userName,
      seq: this.nextSeq(),
      updatedAt: now,
    }).catch(() => {});
  }

  sendReaction(emoji: string) {
    const store = useListenTogetherStore.getState();
    if (!store.isInRoom || !store.roomCode) return;

    const id = `${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
    const timestamp = Date.now();

    if (this.sendReactionFn) {
      this.sendReactionFn({
        id,
        emoji,
        userName: store.userName,
        senderId: store.userId,
        timestamp,
      }).catch(() => {});
    }

    store.addReaction({
      id,
      emoji,
      sender: store.userName,
      timestamp,
    });
  }

  leaveRoom() {
    this.teardownRoom();
    useListenTogetherStore.getState().leaveRoom();
    toast.info('Left Listen Together session.');
  }
}

export const listenTogetherRelay = new ListenTogetherRelay();
