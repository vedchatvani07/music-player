import { JamService, JamMember, JamTrack } from './jam.service';

describe('JamService Unit Test Suite', () => {
  let service: JamService;

  beforeEach(() => {
    service = new JamService();
  });

  it('should be defined', () => {
    expect(service).toBeDefined();
  });

  describe('createRoom', () => {
    it('should create a room with a valid 6-digit code and register host as member', () => {
      const room = service.createRoom('Alex DJ', 'host_101', {
        id: 'track_1',
        title: 'Song Title',
        artist: 'Artist Name',
      });

      expect(room).toBeDefined();
      expect(room.code).toMatch(/^\d{6}$/);
      expect(room.hostId).toBe('host_101');
      expect(room.hostName).toBe('Alex DJ');
      expect(room.members.size).toBe(1);
      expect(room.members.get('host_101')?.member.isHost).toBe(true);
      expect(room.currentTrack?.title).toBe('Song Title');
    });
  });

  describe('joinRoom', () => {
    it('should allow a guest to join an existing room and increment member count', () => {
      const room = service.createRoom('Host Alice', 'host_1');
      const joinResult = service.joinRoom(room.code, 'Guest Bob', 'guest_2');

      expect(joinResult).not.toBeNull();
      expect(joinResult?.member.name).toBe('Guest Bob');
      expect(joinResult?.member.isHost).toBe(false);

      const fetched = service.getRoom(room.code);
      expect(fetched?.members.size).toBe(2);
    });

    it('should return null when trying to join a non-existent room', () => {
      const joinResult = service.joinRoom('000000', 'Stranger', 'anon_1');
      expect(joinResult).toBeNull();
    });
  });

  describe('handleAction', () => {
    it('should update room playback state when PLAY or SEEK action is received', () => {
      const room = service.createRoom('Host Alice', 'host_1');

      service.handleAction(room.code, 'host_1', 'PLAY', { currentTime: 75 });
      let updated = service.getRoom(room.code);
      expect(updated?.isPlaying).toBe(true);
      expect(updated?.currentTime).toBe(75);

      service.handleAction(room.code, 'host_1', 'PAUSE', { currentTime: 80 });
      updated = service.getRoom(room.code);
      expect(updated?.isPlaying).toBe(false);
      expect(updated?.currentTime).toBe(80);
    });

    it('should reject guest control if allowGuestControl is false and sender is not host', () => {
      const room = service.createRoom('Host Alice', 'host_1', null, false); // allowGuestControl = false
      service.joinRoom(room.code, 'Guest Bob', 'guest_2');

      service.handleAction(room.code, 'guest_2', 'PLAY', { currentTime: 10 });
      const updated = service.getRoom(room.code);
      // Play state should not have changed because guest control is disabled
      expect(updated?.isPlaying).toBe(false);
    });
  });

  describe('leaveRoom & DJ Crown Migration', () => {
    it('should migrate the DJ crown to the next remaining member when host leaves', () => {
      const room = service.createRoom('Host Alice', 'host_1');
      service.joinRoom(room.code, 'Guest Bob', 'guest_2');

      const leaveResult = service.leaveRoom(room.code, 'host_1');

      expect(leaveResult.closed).toBe(false);
      expect(leaveResult.newHostId).toBe('guest_2');

      const updated = service.getRoom(room.code);
      expect(updated?.hostId).toBe('guest_2');
      expect(updated?.members.get('guest_2')?.member.isHost).toBe(true);
    });

    it('should close and delete the room when the last remaining member leaves', () => {
      const room = service.createRoom('Solo Host', 'host_solo');
      const leaveResult = service.leaveRoom(room.code, 'host_solo');

      expect(leaveResult.closed).toBe(true);
      expect(service.getRoom(room.code)).toBeNull();
    });
  });
});
