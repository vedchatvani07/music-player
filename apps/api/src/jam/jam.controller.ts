import {
  Controller,
  Post,
  Get,
  Body,
  Param,
  BadRequestException,
  NotFoundException,
} from '@nestjs/common';
import { JamService } from './jam.service';
import type { JamTrack } from './jam.service';


@Controller('jam')
export class JamController {
  constructor(private readonly jamService: JamService) {}

  @Post('create')
  createRoom(
    @Body('hostName') hostName: string,
    @Body('hostId') hostId: string,
    @Body('initialTrack') initialTrack?: JamTrack,
    @Body('allowGuestControl') allowGuestControl?: boolean,
  ) {
    if (!hostId) throw new BadRequestException('hostId is required');
    const room = this.jamService.createRoom(
      hostName || 'DJ Host',
      hostId,
      initialTrack,
      allowGuestControl ?? true,
    );
    return {
      success: true,
      data: this.jamService.serializeRoom(room),
    };
  }

  @Post('join')
  joinRoom(
    @Body('code') code: string,
    @Body('memberName') memberName: string,
    @Body('memberId') memberId: string,
  ) {
    if (!code || !memberId) {
      throw new BadRequestException('code and memberId are required');
    }
    const cleanCode = code.trim().replace(/[^0-9]/g, '');
    const result = this.jamService.joinRoom(
      cleanCode,
      memberName || 'Friend',
      memberId,
    );
    if (!result) {
      throw new NotFoundException(`Room with code "${code}" not found`);
    }
    return {
      success: true,
      data: {
        room: this.jamService.serializeRoom(result.room),
        member: result.member,
      },
    };
  }

  @Get(':code')
  getRoom(@Param('code') code: string) {
    const cleanCode = code.trim().replace(/[^0-9]/g, '');
    const room = this.jamService.getRoom(cleanCode);
    if (!room) {
      throw new NotFoundException(`Room "${code}" not found`);
    }
    return {
      success: true,
      data: this.jamService.serializeRoom(room),
    };
  }

  @Post('action')
  handleAction(
    @Body('code') code: string,
    @Body('senderId') senderId: string,
    @Body('action') action: string,
    @Body('payload') payload: any,
  ) {
    if (!code || !senderId || !action) {
      throw new BadRequestException('code, senderId, and action are required');
    }
    const cleanCode = code.trim().replace(/[^0-9]/g, '');
    const ok = this.jamService.handleAction(cleanCode, senderId, action, payload);
    return { success: ok };
  }

  @Post('reaction')
  sendReaction(
    @Body('code') code: string,
    @Body('senderId') senderId: string,
    @Body('emoji') emoji: string,
  ) {
    if (!code || !senderId || !emoji) {
      throw new BadRequestException('code, senderId, and emoji are required');
    }
    const cleanCode = code.trim().replace(/[^0-9]/g, '');
    this.jamService.handleReaction(cleanCode, senderId, emoji);
    return { success: true };
  }

  @Post('leave')
  leaveRoom(
    @Body('code') code: string,
    @Body('memberId') memberId: string,
  ) {
    if (!code || !memberId) {
      throw new BadRequestException('code and memberId are required');
    }
    const cleanCode = code.trim().replace(/[^0-9]/g, '');
    const result = this.jamService.leaveRoom(cleanCode, memberId);
    return { success: true, ...result };
  }
}
