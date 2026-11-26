import { Module } from '@nestjs/common';
import { JamService } from './jam.service';
import { JamController } from './jam.controller';
import { JamGateway } from './jam.gateway';

@Module({
  controllers: [JamController],
  providers: [JamService, JamGateway],
  exports: [JamService, JamGateway],
})
export class JamModule {}
