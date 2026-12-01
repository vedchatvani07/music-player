import { create } from 'zustand';
import { persist } from 'zustand/middleware';

export interface JamMember {
  id: string;
  name: string;
  isHost: boolean;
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
  duration?: number;
  provider?: string;
  audioUrl?: string;
  streamUrl?: string;
}

export interface JamReaction {
  id: string;
  emoji: string;
  sender: string;
  timestamp: number;
}

interface ListenTogetherState {
  isOpen: boolean;
  isInRoom: boolean;
  roomCode: string | null;
  isHost: boolean;
  userName: string;
  userId: string;
  hostName: string;
  hostId: string;
  allowGuestControl: boolean;
  members: JamMember[];
  currentTrack: JamTrack | null;
  isPlaying: boolean;
  currentTime: number;
  syncLatencyMs: number;
  isConnected: boolean;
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
    allowGuestControl?: boolean;
    members?: JamMember[];
    currentTrack?: JamTrack | null;
    isPlaying?: boolean;
    currentTime?: number;
  }) => void;
  setAllowGuestControl: (allow: boolean) => void;
  setMembers: (members: JamMember[]) => void;
  addMember: (member: JamMember) => void;
  removeMember: (memberId: string) => void;
  setPlaybackState: (isPlaying: boolean, currentTime?: number, track?: JamTrack | null) => void;
  setConnected: (connected: boolean) => void;
  setLatency: (ms: number) => void;
  addReaction: (reaction: JamReaction) => void;
  leaveRoom: () => void;
}

// Generate persistent unique user ID if not existing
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
    (set, get) => ({
      isOpen: false,
      isInRoom: false,
      roomCode: null,
      isHost: false,
      userName: 'Listener',
      userId: getOrCreateUserId(),
      hostName: '',
      hostId: '',
      allowGuestControl: true,
      members: [],
      currentTrack: null,
      isPlaying: false,
      currentTime: 0,
      syncLatencyMs: 0,
      isConnected: false,
      reactions: [],

      openModal: () => set({ isOpen: true }),
      closeModal: () => set({ isOpen: false }),
      toggleModal: () => set((state) => ({ isOpen: !state.isOpen })),

      setUserName: (name) => set({ userName: name }),

      setRoomData: (data) =>
        set((state) => ({
          isInRoom: true,
          roomCode: data.roomCode,
          isHost: data.isHost,
          hostName: data.hostName,
          hostId: data.hostId,
          allowGuestControl:
            data.allowGuestControl !== undefined
              ? data.allowGuestControl
              : state.allowGuestControl,
          members: data.members || state.members,
          currentTrack:
            data.currentTrack !== undefined ? data.currentTrack : state.currentTrack,
          isPlaying: data.isPlaying !== undefined ? data.isPlaying : state.isPlaying,
          currentTime:
            data.currentTime !== undefined ? data.currentTime : state.currentTime,
          isConnected: true,
        })),

      setAllowGuestControl: (allow) => set({ allowGuestControl: allow }),

      setMembers: (members) => set({ members }),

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

      setConnected: (connected) => set({ isConnected: connected }),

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
          members: [],
          reactions: [],
          currentTrack: null,
          isPlaying: false,
          currentTime: 0,
          isConnected: false,
        }),
    }),
    {
      name: 'melo_listen_together_session',
      partialize: (state) => ({
        userName: state.userName,
        userId: state.userId,
      }),
    },
  ),
);
