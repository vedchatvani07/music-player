import { describe, it, expect, beforeEach, vi } from 'vitest';
import { toast } from 'sonner';
import { useListenTogetherStore } from '../useListenTogetherStore';
import {
  generateJamRoomCode,
  listenTogetherRelay,
  normalizeJamServerWsUrl,
} from '../../lib/listenTogetherRelay';
import { usePlayerStore } from '../usePlayerStore';
import {
  applyIncomingJamAction,
  isApplyingRemoteSync,
  resetRemoteSyncLockForTests,
} from '../../hooks/useListenTogetherSync';

describe('Listen Together & Jam Session Store', () => {
  beforeEach(() => {
    useListenTogetherStore.getState().leaveRoom();
    useListenTogetherStore.setState({
      userName: 'Alex Host',
      userId: 'test_user_alex',
      isOpen: false,
    });
  });

  it('should initialize with modal closed and not in room', () => {
    const state = useListenTogetherStore.getState();
    expect(state.isOpen).toBe(false);
    expect(state.isInRoom).toBe(false);
    expect(state.roomCode).toBeNull();
  });

  it('should toggle modal open and closed', () => {
    useListenTogetherStore.getState().openModal();
    expect(useListenTogetherStore.getState().isOpen).toBe(true);

    useListenTogetherStore.getState().closeModal();
    expect(useListenTogetherStore.getState().isOpen).toBe(false);
  });

  it('should populate room data when room is created', () => {
    useListenTogetherStore.getState().setRoomData({
      roomCode: '123456',
      isHost: true,
      hostName: 'Alex Host',
      hostId: 'test_user_alex',
      allowGuestControl: true,
      members: [
        {
          id: 'test_user_alex',
          name: 'Alex Host',
          isHost: true,
          joinedAt: Date.now(),
        },
      ],
      isPlaying: true,
      currentTime: 42,
    });

    const state = useListenTogetherStore.getState();
    expect(state.isInRoom).toBe(true);
    expect(state.roomCode).toBe('123456');
    expect(state.isHost).toBe(true);
    expect(state.members.length).toBe(1);
    expect(state.isPlaying).toBe(true);
    expect(state.currentTime).toBe(42);
  });

  it('should dynamically add and remove room members', () => {
    useListenTogetherStore.getState().setRoomData({
      roomCode: '654321',
      isHost: true,
      hostName: 'Alex Host',
      hostId: 'test_user_alex',
    });

    // Add guest member
    useListenTogetherStore.getState().addMember({
      id: 'guest_user_sam',
      name: 'Sam Guest',
      isHost: false,
      joinedAt: Date.now(),
    });

    expect(useListenTogetherStore.getState().members.length).toBe(1);
    expect(useListenTogetherStore.getState().members[0].name).toBe('Sam Guest');

    // Remove member
    useListenTogetherStore.getState().removeMember('guest_user_sam');
    expect(useListenTogetherStore.getState().members.length).toBe(0);
  });

  it('should append live emoji reactions and limit buffer to recent 16 items', () => {
    for (let i = 0; i < 25; i++) {
      useListenTogetherStore.getState().addReaction({
        id: `react_${i}`,
        emoji: '🔥',
        sender: `user_${i}`,
        timestamp: Date.now(),
      });
    }

    const state = useListenTogetherStore.getState();
    expect(state.reactions.length).toBe(16);
    expect(state.reactions[state.reactions.length - 1].id).toBe('react_24');
  });

  it('should clear room state when leaving room', () => {
    useListenTogetherStore.getState().setRoomData({
      roomCode: '999888',
      isHost: false,
      hostName: 'DJ Host',
      hostId: 'dj_123',
    });

    expect(useListenTogetherStore.getState().isInRoom).toBe(true);

    useListenTogetherStore.getState().leaveRoom();

    const state = useListenTogetherStore.getState();
    expect(state.isInRoom).toBe(false);
    expect(state.roomCode).toBeNull();
    expect(state.members).toEqual([]);
    expect(state.jamQueue).toEqual([]);
    expect(state.reactions).toEqual([]);
  });

  it('should allow clearing username to empty string without auto-resetting while typing', () => {
    useListenTogetherStore.getState().setUserName('CustomUser');
    expect(useListenTogetherStore.getState().userName).toBe('CustomUser');

    // When user backspaces all characters, it should allow empty string
    useListenTogetherStore.getState().setUserName('');
    expect(useListenTogetherStore.getState().userName).toBe('');

    // User types new name
    useListenTogetherStore.getState().setUserName('Ved');
    expect(useListenTogetherStore.getState().userName).toBe('Ved');
  });

  it('tracks collaborative jamQueue cleanly and resets on leaveRoom', () => {
    useListenTogetherStore.getState().setJamQueue([
      {
        queueItemId: 'q1',
        track: {
          id: 'yt-abc',
          title: 'Starboy',
          artist: 'The Weeknd',
        },
        addedByUserId: 'u2',
        addedByName: 'Maya',
        addedAtMs: 12345,
      },
    ]);
    expect(useListenTogetherStore.getState().jamQueue).toHaveLength(1);
    expect(useListenTogetherStore.getState().jamQueue[0].addedByName).toBe('Maya');

    useListenTogetherStore.getState().leaveRoom();
    expect(useListenTogetherStore.getState().jamQueue).toHaveLength(0);
  });

  it('generates valid 6-character uppercase room codes and normalizes worker ws URLs', () => {
    const code = generateJamRoomCode();
    expect(code).toMatch(/^[A-Z0-9]{6}$/);
    expect(normalizeJamServerWsUrl('https://melo-jam.example.workers.dev/')).toBe(
      'wss://melo-jam.example.workers.dev'
    );
  });

  it('syncs controlMode and allowGuestControl cleanly for shared vs host-only rooms', () => {
    useListenTogetherStore.getState().setRoomData({
      roomCode: 'ABC123',
      isHost: false,
      hostName: 'Host',
      hostId: 'host_1',
      controlMode: 'shared',
    });

    let state = useListenTogetherStore.getState();
    expect(state.controlMode).toBe('shared');
    expect(state.allowGuestControl).toBe(true);

    useListenTogetherStore.getState().setControlMode('host-only');
    state = useListenTogetherStore.getState();
    expect(state.controlMode).toBe('host-only');
    expect(state.allowGuestControl).toBe(false);

    useListenTogetherStore.getState().setAllowGuestControl(true);
    state = useListenTogetherStore.getState();
    expect(state.controlMode).toBe('shared');
    expect(state.allowGuestControl).toBe(true);
  });

  it('allows non-host listeners in shared mode to broadcast TRACK_CHANGE and PLAYBACK_STATE', () => {
    const sentFrames: any[] = [];
    const mockSocket = {
      readyState: 1, // WebSocket.OPEN
      send: vi.fn((raw: string) => sentFrames.push(JSON.parse(raw))),
    };
    (listenTogetherRelay as any).socket = mockSocket;

    useListenTogetherStore.getState().setRoomData({
      roomCode: 'SHR123',
      isHost: false,
      hostName: 'Host',
      hostId: 'host_user',
      controlMode: 'shared',
    });

    listenTogetherRelay.sendAction('TRACK_CHANGE', {
      track: {
        id: 'yt-newtrack',
        providerTrackId: 'yt-newtrack',
        title: 'Blinding Lights',
        artist: 'The Weeknd',
        duration: 200,
      },
      isPlaying: true,
      position: 0,
    });

    listenTogetherRelay.sendAction('PAUSE', {
      isPlaying: false,
      position: 42,
      trackId: 'yt-newtrack',
    });

    expect(sentFrames).toHaveLength(2);
    expect(sentFrames[0].type).toBe('TRACK_CHANGE');
    expect(sentFrames[0].track.title).toBe('Blinding Lights');
    expect(sentFrames[1].type).toBe('PLAYBACK_STATE');
    expect(sentFrames[1].isPlaying).toBe(false);
    expect(sentFrames[1].positionMs).toBe(42000);

    (listenTogetherRelay as any).socket = null;
  });

  it('self-heals mismatched active tracks from PLAYBACK_STATE and skips lock on matching heartbeat', () => {
    resetRemoteSyncLockForTests();
    usePlayerStore.setState({
      currentTrack: {
        id: 'yt-old',
        providerTrackId: 'yt-old',
        title: 'Old Song',
        artist: 'Artist A',
        duration: 180,
        provider: 'youtube',
      } as any,
      isPlaying: false,
    });

    const lastTrackIdRef = { current: 'yt-old' as string | null };
    const lastPlayingRef = { current: false };
    const lastRemoteMutationAtRef = { current: 0 };
    const seekMock = vi.fn();

    // 1. Mismatched track in PLAYBACK_STATE must self-heal and enforce target play state
    const mutated = applyIncomingJamAction(
      'PLAYBACK_STATE',
      {
        track: {
          id: 'yt-healed',
          providerTrackId: 'yt-healed',
          title: 'Starboy',
          artist: 'The Weeknd',
          duration: 230,
          source: 'youtube',
        },
        isPlaying: true,
        positionMs: 10000,
        updatedAtServerMs: Date.now(),
      },
      'DJ Host',
      {
        seek: seekMock,
        getCurrentTimeSec: () => 10,
        lastTrackIdRef,
        lastPlayingRef,
        lastRemoteMutationAtRef,
      }
    );

    expect(mutated).toBe(true);
    expect(usePlayerStore.getState().currentTrack?.id).toBe('yt-healed');
    expect(usePlayerStore.getState().isPlaying).toBe(true);
    expect(lastTrackIdRef.current).toBe('yt-healed');

    // 2. Identical host heartbeat must NOT engage the remote sync lock
    resetRemoteSyncLockForTests();
    const heartbeatMutated = applyIncomingJamAction(
      'PLAYBACK_STATE',
      {
        track: {
          id: 'yt-healed',
          providerTrackId: 'yt-healed',
          title: 'Starboy',
          artist: 'The Weeknd',
          duration: 230,
          source: 'youtube',
        },
        isPlaying: true,
        positionMs: 10100,
        updatedAtServerMs: Date.now(),
      },
      'DJ Host',
      {
        seek: seekMock,
        getCurrentTimeSec: () => 10.1,
        lastTrackIdRef,
        lastPlayingRef,
        lastRemoteMutationAtRef,
      }
    );

    expect(heartbeatMutated).toBe(false);
    expect(isApplyingRemoteSync()).toBe(false);
  });

  it('shows Paused by / Resumed by toasts only for remote non-heartbeat PLAYBACK_STATE toggles', () => {
    const toastSpy = vi.spyOn(toast, 'info').mockImplementation(() => '');
    useListenTogetherStore.setState({ userId: 'local_user' });
    usePlayerStore.setState({
      currentTrack: {
        id: 'yt-t1',
        providerTrackId: 'yt-t1',
        title: 'Nightcall',
        artist: 'Kavinsky',
        duration: 250,
        provider: 'youtube',
      } as any,
      isPlaying: true,
    });

    const refs = {
      seek: vi.fn(),
      getCurrentTimeSec: () => 20,
      lastTrackIdRef: { current: 'yt-t1' as string | null },
      lastPlayingRef: { current: true },
      lastRemoteMutationAtRef: { current: 0 },
    };

    // Remote peer pauses
    applyIncomingJamAction(
      'PLAYBACK_STATE',
      { isPlaying: false, positionMs: 20000, senderId: 'remote_maya', heartbeat: false },
      'Maya',
      refs
    );
    expect(toastSpy).toHaveBeenCalledWith('Paused by Maya');

    // Heartbeat must never toast
    toastSpy.mockClear();
    applyIncomingJamAction(
      'PLAYBACK_STATE',
      { isPlaying: true, positionMs: 20000, senderId: 'remote_maya', heartbeat: true },
      'Maya',
      refs
    );
    expect(toastSpy).not.toHaveBeenCalled();

    // Remote peer resumes cleanly
    usePlayerStore.setState({ isPlaying: false });
    refs.lastPlayingRef.current = false;
    applyIncomingJamAction(
      'PLAYBACK_STATE',
      { isPlaying: true, positionMs: 20000, senderId: 'remote_maya', heartbeat: false },
      'Maya',
      refs
    );
    expect(toastSpy).toHaveBeenCalledWith('Resumed by Maya');
  });
});
