import { useListenTogetherStore } from '../store/useListenTogetherStore';
import { toast } from 'sonner';

class ListenTogetherRelay {
  private ws: WebSocket | null = null;
  private reconnectTimer: any = null;
  private pingInterval: any = null;
  private pingStartTime = 0;

  private getWsUrl(): string {
    if (typeof window === 'undefined') return '';
    const protocol = window.location.protocol === 'https:' ? 'wss:' : 'ws:';
    const host = (window.location.hostname && window.location.hostname !== 'localhost' && !window.location.hostname.includes('tauri'))
      ? window.location.hostname
      : 'localhost';
    return `${protocol}//${host}:3001/ws/listen-together`;
  }

  private getApiUrl(): string {
    if (typeof window === 'undefined') return '';
    const host = (window.location.hostname && window.location.hostname !== 'localhost' && !window.location.hostname.includes('tauri'))
      ? window.location.hostname
      : 'localhost';
    return `http://${host}:3001/jam`;
  }

  connect() {
    if (typeof window === 'undefined') return;
    if (this.ws && (this.ws.readyState === WebSocket.OPEN || this.ws.readyState === WebSocket.CONNECTING)) {
      return;
    }

    try {
      const url = this.getWsUrl();
      this.ws = new WebSocket(url);

      this.ws.onopen = () => {
        useListenTogetherStore.getState().setConnected(true);
        this.startHeartbeat();

        // If we were already in a room before connection dropped, re-join
        const { roomCode, userName, userId, isHost, currentTrack, allowGuestControl } =
          useListenTogetherStore.getState();

        if (roomCode) {
          if (isHost) {
            this.send({
              type: 'CREATE_ROOM',
              memberId: userId,
              memberName: userName,
              initialTrack: currentTrack,
              allowGuestControl,
            });

          } else {
            this.send({
              type: 'JOIN_ROOM',
              code: roomCode,
              memberId: userId,
              memberName: userName,
            });
          }
        }
      };

      this.ws.onmessage = (event) => {
        try {
          const data = JSON.parse(event.data);
          this.handleMessage(data);
        } catch {}
      };

      this.ws.onclose = () => {
        useListenTogetherStore.getState().setConnected(false);
        this.stopHeartbeat();
        this.scheduleReconnect();
      };

      this.ws.onerror = () => {
        useListenTogetherStore.getState().setConnected(false);
      };
    } catch {
      useListenTogetherStore.getState().setConnected(false);
      this.scheduleReconnect();
    }
  }

  private startHeartbeat() {
    this.stopHeartbeat();
    this.pingInterval = setInterval(() => {
      if (this.ws?.readyState === WebSocket.OPEN) {
        this.pingStartTime = Date.now();
        this.send({ type: 'PING' });
      }
    }, 15000);
  }

  private stopHeartbeat() {
    if (this.pingInterval) {
      clearInterval(this.pingInterval);
      this.pingInterval = null;
    }
  }

  private scheduleReconnect() {
    if (this.reconnectTimer) return;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      const { isInRoom } = useListenTogetherStore.getState();
      if (isInRoom) {
        this.connect();
      }
    }, 3000);
  }

  private handleMessage(data: any) {
    const store = useListenTogetherStore.getState();

    switch (data.type) {
      case 'ROOM_CREATED':
      case 'JOINED_SUCCESS': {
        const room = data.room;
        store.setRoomData({
          roomCode: room.code,
          isHost: room.hostId === store.userId,
          hostName: room.hostName,
          hostId: room.hostId,
          allowGuestControl: room.allowGuestControl,
          members: room.members,
          currentTrack: room.currentTrack,
          isPlaying: room.isPlaying,
          currentTime: room.currentTime,
        });
        toast.success(`Connected to room: ${room.code}`);
        break;
      }

      case 'MEMBER_JOINED': {
        store.addMember(data.member);
        toast.info(`${data.member.name} joined the jam!`);
        break;
      }

      case 'MEMBER_LEFT': {
        store.removeMember(data.memberId);
        if (data.memberName) {
          toast.info(`${data.memberName} left the jam.`);
        }
        if (data.newHostId && data.newHostId === store.userId) {
          store.setRoomData({
            roomCode: store.roomCode!,
            isHost: true,
            hostName: store.userName,
            hostId: store.userId,
          });
          toast.success("👑 You are now the DJ Host of this room!");
        }
        break;
      }

      case 'ACTION': {
        // Dispatched to useListenTogetherSync hook via event or store state
        window.dispatchEvent(
          new CustomEvent('melo_jam_action', { detail: data }),
        );
        break;
      }

      case 'REACTION': {
        store.addReaction({
          id: data.id || Math.random().toString(),
          emoji: data.emoji,
          sender: data.sender,
          timestamp: data.timestamp || Date.now(),
        });
        break;
      }

      case 'PONG': {
        if (this.pingStartTime > 0) {
          const latency = Math.round(Date.now() - this.pingStartTime);
          store.setLatency(latency);
        }
        break;
      }

      case 'ERROR': {
        toast.error(data.message || 'Listen Together room error');
        break;
      }
    }
  }

  private send(payload: any) {
    if (this.ws && this.ws.readyState === WebSocket.OPEN) {
      this.ws.send(JSON.stringify(payload));
    }
  }

  async createRoom(
    hostName: string,
    initialTrack?: any,
    allowGuestControl = true,
  ): Promise<string | null> {
    const store = useListenTogetherStore.getState();
    const userId = store.userId;

    this.connect();

    // REST fallback or primary creation
    try {
      const res = await fetch(`${this.getApiUrl()}/create`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          hostName,
          hostId: userId,
          initialTrack,
          allowGuestControl,
        }),
      });

      if (res.ok) {
        const json = await res.json();
        const room = json.data;
        store.setRoomData({
          roomCode: room.code,
          isHost: true,
          hostName: room.hostName,
          hostId: room.hostId,
          allowGuestControl: room.allowGuestControl,
          members: room.members,
          currentTrack: room.currentTrack,
        });

        // Inform websocket of our room membership
        this.send({
          type: 'JOIN_ROOM',
          code: room.code,
          memberId: userId,
          memberName: hostName,
        });

        return room.code;
      }
    } catch {
      // Local client fallback code if backend unavailable
      const fallbackCode = Math.floor(100000 + Math.random() * 900000).toString();
      store.setRoomData({
        roomCode: fallbackCode,
        isHost: true,
        hostName,
        hostId: userId,
        allowGuestControl,
      });
      return fallbackCode;
    }

    return null;
  }

  async joinRoom(code: string, memberName: string): Promise<boolean> {
    const cleanCode = code.trim().replace(/[^0-9]/g, '');
    const store = useListenTogetherStore.getState();
    const userId = store.userId;

    this.connect();

    try {
      const res = await fetch(`${this.getApiUrl()}/join`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          code: cleanCode,
          memberName,
          memberId: userId,
        }),
      });

      if (res.ok) {
        const json = await res.json();
        const { room } = json.data;
        store.setRoomData({
          roomCode: room.code,
          isHost: room.hostId === userId,
          hostName: room.hostName,
          hostId: room.hostId,
          allowGuestControl: room.allowGuestControl,
          members: room.members,
          currentTrack: room.currentTrack,
          isPlaying: room.isPlaying,
          currentTime: room.currentTime,
        });

        this.send({
          type: 'JOIN_ROOM',
          code: room.code,
          memberId: userId,
          memberName,
        });

        return true;
      } else {
        toast.error(`Could not find room "${cleanCode}". Please verify code.`);
        return false;
      }
    } catch (e: any) {
      toast.error('Network error joining room.');
      return false;
    }
  }

  sendAction(action: string, payload: any) {
    const store = useListenTogetherStore.getState();
    if (!store.roomCode) return;

    this.send({
      type: 'ACTION',
      code: store.roomCode,
      memberId: store.userId,
      action,
      payload,
    });

    // Also fire via REST for guaranteed delivery
    fetch(`${this.getApiUrl()}/action`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        code: store.roomCode,
        senderId: store.userId,
        action,
        payload,
      }),
    }).catch(() => {});
  }

  sendReaction(emoji: string) {
    const store = useListenTogetherStore.getState();
    if (!store.roomCode) return;

    this.send({
      type: 'REACTION',
      code: store.roomCode,
      memberId: store.userId,
      emoji,
    });

    // Also fire locally
    store.addReaction({
      id: Math.random().toString(),
      emoji,
      sender: store.userName,
      timestamp: Date.now(),
    });
  }

  leaveRoom() {
    const store = useListenTogetherStore.getState();
    if (store.roomCode) {
      fetch(`${this.getApiUrl()}/leave`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          code: store.roomCode,
          memberId: store.userId,
        }),
      }).catch(() => {});
    }
    this.stopHeartbeat();
    if (this.ws) {
      this.ws.close();
      this.ws = null;
    }
    store.leaveRoom();
    toast.info('Left Listen Together session.');
  }
}

export const listenTogetherRelay = new ListenTogetherRelay();
