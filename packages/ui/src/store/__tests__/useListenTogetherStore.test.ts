import { describe, it, expect, beforeEach } from 'vitest';
import { useListenTogetherStore } from '../useListenTogetherStore';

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
});
