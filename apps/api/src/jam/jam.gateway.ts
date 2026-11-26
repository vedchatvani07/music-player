import { Injectable, Logger, OnModuleDestroy } from '@nestjs/common';
import { WebSocketServer, WebSocket } from 'ws';
import { JamService } from './jam.service';
import type { IncomingMessage } from 'http';

@Injectable()
export class JamGateway implements OnModuleDestroy {
  private readonly logger = new Logger(JamGateway.name);
  private wss: WebSocketServer | null = null;

  constructor(private readonly jamService: JamService) {}

  initWebSocketServer(server: any) {
    if (this.wss) return;
    this.wss = new WebSocketServer({ server, path: '/ws/listen-together' });
    this.logger.log('[Listen Together] WebSocket relay server listening on /ws/listen-together');

    this.wss.on('connection', (ws: WebSocket, req: IncomingMessage) => {
      let currentCode: string | null = null;
      let currentMemberId: string | null = null;

      ws.on('message', (data: Buffer | string) => {
        try {
          const msg = JSON.parse(data.toString());
          const {
            type,
            code,
            memberId,
            memberName,
            action,
            payload,
            emoji,
            initialTrack,
            allowGuestControl,
          } = msg;

          if (type === 'CREATE_ROOM') {
            const room = this.jamService.createRoom(
              memberName || 'DJ Host',
              memberId,
              initialTrack,
              allowGuestControl ?? true,
              ws,
            );
            currentCode = room.code;
            currentMemberId = memberId;
            ws.send(
              JSON.stringify({
                type: 'ROOM_CREATED',
                room: this.jamService.serializeRoom(room),
              }),
            );
          } else if (type === 'JOIN_ROOM') {
            const cleanCode = (code || '').trim().replace(/[^0-9]/g, '');
            const result = this.jamService.joinRoom(cleanCode, memberName, memberId, ws);
            if (!result) {
              ws.send(
                JSON.stringify({
                  type: 'ERROR',
                  message: `Room "${code}" not found`,
                }),
              );
              return;
            }
            currentCode = cleanCode;
            currentMemberId = memberId;
            ws.send(
              JSON.stringify({
                type: 'JOINED_SUCCESS',
                room: this.jamService.serializeRoom(result.room),
                member: result.member,
              }),
            );
          } else if (type === 'ACTION') {
            const cleanCode = (code || currentCode || '').trim().replace(/[^0-9]/g, '');
            const sender = memberId || currentMemberId;
            if (cleanCode && sender && action) {
              this.jamService.handleAction(cleanCode, sender, action, payload);
            }
          } else if (type === 'REACTION') {
            const cleanCode = (code || currentCode || '').trim().replace(/[^0-9]/g, '');
            const sender = memberId || currentMemberId;
            if (cleanCode && sender && emoji) {
              this.jamService.handleReaction(cleanCode, sender, emoji);
            }
          } else if (type === 'PING') {
            ws.send(JSON.stringify({ type: 'PONG', timestamp: Date.now() }));
          }
        } catch (e: any) {
          this.logger.error(`Error processing WebSocket message: ${e.message}`);
        }
      });

      ws.on('close', () => {
        if (currentCode && currentMemberId) {
          this.jamService.leaveRoom(currentCode, currentMemberId);
        }
      });
    });
  }

  onModuleDestroy() {
    if (this.wss) {
      this.wss.close();
      this.wss = null;
    }
  }
}
