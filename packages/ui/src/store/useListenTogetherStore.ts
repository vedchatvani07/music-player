import { create } from 'zustand';
import { persist } from 'zustand/middleware';

export interface JamMember {
  id: string;
  name: string;
  isHost: boolean;
  platform?: string;
  avatar?: string;
  joinedAt: number;
}

export interface JamTrack {
  id: string;
  providerTrackId?: string;
  title: string;
  artist: string;
  album?: string;
  albumId?: string;
  albumArt?: string;
  coverUrl?: string;
  thumbnail?: string;
  duration?: number;
  provider?: string;
  source?: string;
  audioUrl?: string;
  streamUrl?: string;
}

export interface JamQueueItem {
  queueItemId: string;
  track: JamTrack;
  addedByUserId: string;
  addedByName: string;
  addedAtMs: number;
}

export interface JamReaction {
  id: string;
  emoji: string;
  sender: string;
  timestamp: number;
}

export type JamControlMode = 'shared' | 'host-only';

interface ListenTogetherState {
  isOpen: boolean;
  isInRoom: boolean;
  roomCode: string | null;
  isHost: boolean;
  userName: string;
  userId: string;
  hostName: string;
  hostId: string;
  controlMode: JamControlMode;
  allowGuestControl: boolean;
  jamAutoplay: boolean;
  jamHistoryIds: string[];
  members: JamMember[];
  jamQueue: JamQueueItem[];
  currentTrack: JamTrack | null;
  isPlaying: boolean;
  currentTime: number;
  seqId: number;
  stateVersion: number;
  clockOffsetMs: number;
  syncLatencyMs: number;
  isConnected: boolean;
  isConnecting: boolean;
  reactions: JamReaction[];

  // Actions
  openModal: () => void;
  closeModal: () => void;
  toggleModal: () => void;
  setUserName: (name: string) => void;
  setRoomData: (data: {
    roomCode: string;
    isHost: boolean;
    hostName: string;
    hostId: string;
    controlMode?: JamControlMode;
    allowGuestControl?: boolean;
    members?: JamMember[];
    jamQueue?: JamQueueItem[];
    currentTrack?: JamTrack | null;
    isPlaying?: boolean;
    currentTime?: number;
    seqId?: number;
    stateVersion?: number;
  }) => void;
  setAllowGuestControl: (allow: boolean) => void;
  setControlMode: (mode: JamControlMode) => void;
  setJamAutoplay: (enabled: boolean) => void;
  recordJamPlayedTrack: (trackId: string) => void;
  setMembers: (members: JamMember[]) => void;
  setJamQueue: (queue: JamQueueItem[]) => void;
  addMember: (member: JamMember) => void;
  removeMember: (memberId: string) => void;
  setPlaybackState: (isPlaying: boolean, currentTime?: number, track?: JamTrack | null) => void;
  setSeqId: (seqId: number) => void;
  setStateVersion: (stateVersion: number) => void;
  setClockOffsetMs: (offsetMs: number) => void;
  setConnected: (connected: boolean) => void;
  setConnecting: (connecting: boolean) => void;
  setLatency: (ms: number) => void;
  addReaction: (reaction: JamReaction) => void;
  leaveRoom: () => void;
}

const getOrCreateUserId = () => {
  if (typeof window === 'undefined') return 'user_' + Math.random().toString(36).slice(2, 9);
  let id = localStorage.getItem('melo_listen_together_user_id');
  if (!id) {
    id = 'user_' + Math.random().toString(36).slice(2, 9);
    localStorage.setItem('melo_listen_together_user_id', id);
  }
  return id;
};

export const useListenTogetherStore = create<ListenTogetherState>()(
  persist(
    (set) => ({
      isOpen: false,
      isInRoom: false,
      roomCode: null,
      isHost: false,
      userName: 'Listener',
      userId: getOrCreateUserId(),
      hostName: '',
      hostId: '',
      controlMode: 'shared',
      allowGuestControl: true,
      jamAutoplay: true,
      jamHistoryIds: [],
      members: [],
      jamQueue: [],
      currentTrack: null,
      isPlaying: false,
      currentTime: 0,
      seqId: 0,
      stateVersion: 0,
      clockOffsetMs: 0,
      syncLatencyMs: 0,
      isConnected: false,
      isConnecting: false,
      reactions: [],

      openModal: () => set({ isOpen: true }),
      closeModal: () => set({ isOpen: false }),
      toggleModal: () => set((state) => ({ isOpen: !state.isOpen })),

      setUserName: (name) => set({ userName: name }),

      setRoomData: (data) =>
        set((state) => {
          const resolvedControlMode: JamControlMode =
            data.controlMode !== undefined
              ? data.controlMode
              : data.allowGuestControl !== undefined
              ? data.allowGuestControl
                ? 'shared'
                : 'host-only'
              : state.controlMode;
          const resolvedAllowGuest = resolvedControlMode === 'shared';
          return {
            isInRoom: true,
            roomCode: data.roomCode,
            isHost: data.isHost,
            hostName: data.hostName,
            hostId: data.hostId,
            controlMode: resolvedControlMode,
            allowGuestControl: resolvedAllowGuest,
            members: data.members || state.members,
            jamQueue: data.jamQueue !== undefined ? data.jamQueue : state.jamQueue,
            currentTrack:
              data.currentTrack !== undefined ? data.currentTrack : state.currentTrack,
            isPlaying: data.isPlaying !== undefined ? data.isPlaying : state.isPlaying,
            currentTime:
              data.currentTime !== undefined ? data.currentTime : state.currentTime,
            seqId: data.seqId !== undefined ? data.seqId : state.seqId,
            stateVersion:
              data.stateVersion !== undefined
                ? data.stateVersion
                : data.seqId !== undefined
                ? data.seqId
                : state.stateVersion,
            isConnected: true,
          };
        }),

      setAllowGuestControl: (allow) =>
        set({
          allowGuestControl: allow,
          controlMode: allow ? 'shared' : 'host-only',
        }),
      setControlMode: (controlMode) =>
        set({
          controlMode,
          allowGuestControl: controlMode === 'shared',
        }),
      setJamAutoplay: (jamAutoplay) => set({ jamAutoplay }),
      recordJamPlayedTrack: (trackId) =>
        set((state) => {
          const cleanId = String(trackId || '').trim();
          if (!cleanId || state.jamHistoryIds.includes(cleanId)) return state;
          return { jamHistoryIds: [...state.jamHistoryIds.slice(-99), cleanId] };
        }),
      setMembers: (members) => set({ members }),
      setJamQueue: (jamQueue) => set({ jamQueue }),

      addMember: (member) =>
        set((state) => {
          if (state.members.some((m) => m.id === member.id)) {
            return {
              members: state.members.map((m) => (m.id === member.id ? member : m)),
            };
          }
          return { members: [...state.members, member] };
        }),

      removeMember: (memberId) =>
        set((state) => ({
          members: state.members.filter((m) => m.id !== memberId),
        })),

      setPlaybackState: (isPlaying, currentTime, track) =>
        set((state) => ({
          isPlaying,
          currentTime: currentTime !== undefined ? currentTime : state.currentTime,
          currentTrack: track !== undefined ? track : state.currentTrack,
        })),

      setSeqId: (seqId) => set({ seqId }),
      setStateVersion: (stateVersion) => set({ stateVersion, seqId: stateVersion }),
      setClockOffsetMs: (clockOffsetMs) => set({ clockOffsetMs }),
      setConnected: (connected) => set({ isConnected: connected }),
      setConnecting: (connecting) => set({ isConnecting: connecting }),
      setLatency: (ms) => set({ syncLatencyMs: ms }),

      addReaction: (reaction) =>
        set((state) => ({
          reactions: [...state.reactions.slice(-15), reaction],
        })),

      leaveRoom: () =>
        set({
          isInRoom: false,
          roomCode: null,
          isHost: false,
          hostName: '',
          hostId: '',
          controlMode: 'shared',
          allowGuestControl: true,
          jamAutoplay: true,
          jamHistoryIds: [],
          members: [],
          jamQueue: [],
          reactions: [],
          currentTrack: null,
          isPlaying: false,
          currentTime: 0,
          seqId: 0,
          stateVersion: 0,
          clockOffsetMs: 0,
          syncLatencyMs: 0,
          isConnected: false,
          isConnecting: false,
        }),
    }),
    {
      name: 'melo_listen_together_session',
      partialize: (state) => ({
        userName: state.userName,
        userId: state.userId,
      }),
    }
  )
);
