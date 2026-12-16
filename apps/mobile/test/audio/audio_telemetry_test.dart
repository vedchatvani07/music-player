import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/audio_telemetry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AudioTelemetry', () {
    test('generates smooth zero-permission envelope when playing without mic permission', () async {
      final telemetry = AudioTelemetry(
        channel: const EventChannel('com.melo.mobile/test_audio_telemetry_1'),
        hasRecordAudioPermission: () async => false,
      );
      addTearDown(telemetry.dispose);

      await telemetry.updatePlaybackState(isPlaying: true, positionMs: 1000);
      expect(telemetry.isTimerRunning, isTrue);

      final frames = <double>[];
      for (var i = 0; i < 12; i++) {
        final frame = telemetry.stepTick(
          elapsed: const Duration(milliseconds: 33),
        );
        expect(frame.rawBass, inInclusiveRange(0.0, 1.0));
        expect(frame.rawEnergy, inInclusiveRange(0.0, 1.0));
        expect(frame.smoothBass, inInclusiveRange(0.0, 1.0));
        expect(frame.smoothEnergy, inInclusiveRange(0.0, 1.0));
        frames.add(frame.smoothBass);
      }

      expect(frames.last, greaterThan(0.05));
    });

    test('applies exponential lerpFactor smoothing on raw samples', () async {
      final telemetry = AudioTelemetry(
        hasRecordAudioPermission: () async => true,
        channel: const EventChannel('com.melo.mobile/test_audio_telemetry_2'),
      );
      addTearDown(telemetry.dispose);

      await telemetry.updatePlaybackState(isPlaying: true);
      telemetry.ingestRawSample(bass: 1.0, energy: 0.8);
      final first = telemetry.stepTick(elapsed: const Duration(milliseconds: 33));
      expect(first.smoothBass, closeTo(0.13, 0.001));
      expect(first.smoothEnergy, closeTo(0.104, 0.001));

      telemetry.ingestRawSample(bass: 1.0, energy: 0.8);
      final second = telemetry.stepTick(elapsed: const Duration(milliseconds: 33));
      expect(second.smoothBass, greaterThan(first.smoothBass));
      expect(second.smoothBass, lessThan(1.0));
    });

    test('decays smoothly to zero and stops timer when paused', () async {
      final telemetry = AudioTelemetry(
        hasRecordAudioPermission: () async => false,
        channel: const EventChannel('com.melo.mobile/test_audio_telemetry_3'),
      );
      addTearDown(telemetry.dispose);

      await telemetry.updatePlaybackState(isPlaying: true, positionMs: 500);
      for (var i = 0; i < 15; i++) {
        telemetry.stepTick(elapsed: const Duration(milliseconds: 33));
      }
      expect(telemetry.currentFrame.smoothBass, greaterThan(0.05));

      await telemetry.updatePlaybackState(isPlaying: false);

      var finalFrame = telemetry.currentFrame;
      for (var i = 0; i < 80 && telemetry.isTimerRunning; i++) {
        finalFrame = telemetry.stepTick(
          elapsed: const Duration(milliseconds: 33),
        );
      }

      expect(telemetry.isTimerRunning, isFalse);
      expect(finalFrame.smoothBass, equals(0.0));
      expect(finalFrame.smoothEnergy, equals(0.0));
    });
  });
}
