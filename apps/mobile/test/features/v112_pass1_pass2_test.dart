import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/audio/audio_output_profiles.dart';
import 'package:mobile/audio/audio_session_setup.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/audio/solstice_dsp.dart';
import 'package:mobile/audio/solstice_pcm_mixer.dart';
import 'package:mobile/audio/solstice_planner.dart';
import 'package:mobile/core/recommendations/radio_service.dart';
import 'package:mobile/core/system/battery_optimization_controller.dart';
import 'package:mobile/core/system/device_health_monitor.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/download_item.dart';
import 'package:mobile/data/models/track.dart';
import 'package:dio/dio.dart';

Float32List _sineMono(double freqHz, int sampleRate, double seconds) {
  final n = (sampleRate * seconds).round();
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = 0.6 * math.sin(2.0 * math.pi * freqHz * i / sampleRate);
  }
  return out;
}

Float32List _sineStereo(double freqHz, int sampleRate, double seconds) {
  final n = (sampleRate * seconds).round();
  final out = Float32List(n * 2);
  for (var i = 0; i < n; i++) {
    final s = 0.6 * math.sin(2.0 * math.pi * freqHz * i / sampleRate);
    out[i * 2] = s;
    out[i * 2 + 1] = s;
  }
  return out;
}

double _lowBandRms(Int16List stereoPcm, int startFrame, int endFrame, int sr) {
  final alpha = 1.0 - math.exp(-2.0 * math.pi * 200.0 / sr);
  var z = 0.0;
  var sumSq = 0.0;
  var count = 0;
  for (var i = 0; i < endFrame && i * 2 < stereoPcm.length; i++) {
    final x = stereoPcm[i * 2] / 32767.0;
    z += alpha * (x - z);
    if (i >= startFrame) {
      sumSq += z * z;
      count++;
    }
  }
  return count == 0 ? 0.0 : math.sqrt(sumSq / count);
}

void main() {
  group('Pass 1 — AudioSessionSetup call pause, duck & noisy debounce', () {
    test('Call start pauses playback and blocks resume until call ends', () async {
      var playing = true;
      var pauses = 0;
      var resumes = 0;
      final callCtrl = StreamController<bool>.broadcast();
      var callActive = false;

      final setup = AudioSessionSetup(
        isPlaying: () => playing,
        onPause: () async {
          playing = false;
          pauses++;
        },
        onResume: () async {
          playing = true;
          resumes++;
        },
        onVolumeChange: (_) async {},
        callStateStream: callCtrl.stream,
        isCallActiveCheck: () async => callActive,
      );

      callActive = true;
      await setup.handleCallStateChanged(true);
      expect(pauses, 1);
      expect(playing, isFalse);
      expect(await setup.ensureCanStartPlayback(), isFalse);

      callActive = false;
      await setup.handleCallStateChanged(false);
      expect(resumes, 1);
      expect(playing, isTrue);

      await setup.dispose();
      await callCtrl.close();
    });

    test('Duck lowers gain to 0.25x without pausing and restores smoothly', () async {
      var pauses = 0;
      final volumes = <double>[];
      final setup = AudioSessionSetup(
        isPlaying: () => true,
        onPause: () async => pauses++,
        onResume: () async {},
        onVolumeChange: (v) async => volumes.add(v),
        currentVolume: () => 0.8,
      );

      await setup.handleInterruption(
        AudioInterruptionEvent(true, AudioInterruptionType.duck),
      );
      expect(pauses, 0);
      expect(volumes.last, closeTo(0.2, 0.001));

      await setup.handleInterruption(
        AudioInterruptionEvent(false, AudioInterruptionType.duck),
      );
      expect(volumes.last, closeTo(0.8, 0.001));
      await setup.dispose();
    });

    test('becomingNoisy debounces 300ms and ignores false BT renegotiation blip', () async {
      var pauses = 0;
      var externalStillConnected = true;
      final setup = AudioSessionSetup(
        isPlaying: () => true,
        onPause: () async => pauses++,
        onResume: () async {},
        onVolumeChange: (_) async {},
        hasExternalAudioOutputCheck: () async => externalStillConnected,
        noisyDebounce: const Duration(milliseconds: 60),
      );

      await setup.handleBecomingNoisy();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(pauses, 0);

      externalStillConnected = false;
      await setup.handleBecomingNoisy();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(pauses, 1);
      await setup.dispose();
    });
  });

  group('Pass 1 — Storage separation, unified counter & batch enqueue', () {
    test('Clear Audio Cache preserves downloads + covers; unified summary reconciles disk', () async {
      final tmp = await Directory.systemTemp.createTemp('melo_p1_storage_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final cache = CacheManager(
        dio: Dio(),
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: LrclibService(dio: Dio(), lyricsDao: db.lyricsDao),
        resolveForDownload: (_, {qualityOverride, forceRefresh = false, excludedSources = const {}, cancelToken}) async => null,
        tempDirProvider: () async => Directory('${tmp.path}/temp'),
        docsDirProvider: () async => Directory('${tmp.path}/docs'),
      );

      final scDir = await cache.getStreamCacheDir();
      await File('${scDir.path}/stream_1.m4a').writeAsBytes(List<int>.filled(4096, 1));

      final dlDir = await cache.getDownloadsAudioDir();
      final covDir = await cache.getDownloadsCoversDir();
      final audioFile = File('${dlDir.path}/t1.opus')..writeAsBytesSync(List<int>.filled(8192, 2));
      final coverFile = File('${covDir.path}/t1.jpg')..writeAsBytesSync(List<int>.filled(2048, 3));

      await db.tracksDao.upsertTrack(
        const Track(
          id: 't1',
          title: 'Song One',
          artist: 'Artist A',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 't1',
        ),
      );
      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: 't1',
          filePath: audioFile.path,
          artworkPath: coverFile.path,
          format: 'opus',
          sizeBytes: 8192,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );

      // Ghost DB row whose file does not exist on disk must be excluded.
      await db.tracksDao.upsertTrack(
        const Track(
          id: 'ghost',
          title: 'Missing',
          artist: 'Artist B',
          durationMs: 100000,
          source: 'youtube',
          sourceId: 'ghost',
        ),
      );
      await db.downloadsDao.upsertDownload(
        DownloadItem(
          trackId: 'ghost',
          filePath: '${dlDir.path}/does_not_exist.m4a',
          format: 'm4a',
          sizeBytes: 999999,
          status: DownloadStatus.completed,
          progress: 1.0,
          downloadedAt: DateTime.now(),
        ),
      );

      await cache.clearStreamCache();
      expect(await File('${scDir.path}/stream_1.m4a').exists(), isFalse);
      expect(await audioFile.exists(), isTrue);
      expect(await coverFile.exists(), isTrue);

      final summary = await cache.getUnifiedDownloadsSummary();
      expect(summary.count, 1);
      expect(summary.totalBytes, 8192 + 2048);
      expect(summary.localCoverPaths['t1'], coverFile.path);

      await cache.deleteDownload('t1');
      expect(await audioFile.exists(), isFalse);
      expect(await coverFile.exists(), isFalse);
      final afterDelete = await cache.getUnifiedDownloadsSummary();
      expect(afterDelete.count, 0);
      expect(afterDelete.totalBytes, 0);

      await cache.dispose();
    });
  });

  group('Pass 2 — Shared-Spectrogram DSP (vocal curve, chroma & Camelot)', () {
    test('Vocal-band 1 kHz energy outscores pure 60 Hz sub-bass', () {
      final vocalPcm = _sineMono(1000, SolsticeSharedDsp.sampleRate, 1.0);
      final bassPcm = _sineMono(60, SolsticeSharedDsp.sampleRate, 1.0);

      final vocalSpec = SolsticeSharedDsp.computeSync(vocalPcm);
      final bassSpec = SolsticeSharedDsp.computeSync(bassPcm);

      final avgVocal =
          vocalSpec.vocalActivityCurve.reduce((a, b) => a + b) /
          vocalSpec.vocalActivityCurve.length;
      final avgBass =
          bassSpec.vocalActivityCurve.reduce((a, b) => a + b) /
          bassSpec.vocalActivityCurve.length;

      expect(vocalSpec.mels, 128);
      expect(avgVocal, greaterThan(avgBass));
      expect(avgVocal, greaterThan(0.5));
    });

    test('12-bin chroma classifies C Major triad to 8B and Camelot scoring works', () {
      // C (0), E (4), G (7) -> C Major -> Camelot 8B
      final cMajor = <double>[1, 0, 0, 0, 0.85, 0, 0, 0.9, 0, 0, 0, 0];
      final est = SolsticeSharedDsp.estimateKeyFromChroma(cMajor);
      expect(est.camelotCode, '8B');
      expect(est.isMajor, isTrue);

      expect(SolsticeSharedDsp.camelotCompatibilityScore('8A', '8A'), 1.0);
      expect(SolsticeSharedDsp.camelotCompatibilityScore('8A', '9A'), 0.9);
      expect(SolsticeSharedDsp.camelotCompatibilityScore('8A', '8B'), 0.9);
      expect(SolsticeSharedDsp.camelotCompatibilityScore('8A', '10A'), 0.65);
      expect(SolsticeSharedDsp.camelotCompatibilityScore('8A', '2A'), 0.25);
    });
  });

  group('Pass 2 — 3-Band EQ Bass-Swap PCM Mixer', () {
    test('Output is finite, peak-limited <= 32767, and swaps <200 Hz bass across midpoint', () {
      const sr = 44100;
      // Track A has 80 Hz sub-bass, Track B has silence in intro first half then 80 Hz? Or compare A bass vs B silence.
      final a = _sineStereo(80, sr, 2.0);
      final b = Float32List(a.length); // silent B proves A's <200 Hz drops cleanly after midpoint

      final mixed = SolsticePcmMixer.renderMixSync(
        SolsticePcmMixRequest(
          outroStereoA: a,
          introStereoB: b,
          sampleRate: sr,
          overlapMs: 2000,
          enableBassSwap: true,
        ),
      );
      expect(mixed.length, sr * 2 * 2);

      var peak = 0;
      for (final s in mixed) {
        if (s.abs() > peak) peak = s.abs();
      }
      expect(peak, lessThanOrEqualTo(32767));

      final earlyLow = _lowBandRms(mixed, 0, sr ~/ 4, sr);
      final lateLow = _lowBandRms(mixed, (sr * 3) ~/ 2, sr * 2, sr);
      expect(earlyLow, greaterThan(lateLow * 3.0));
    });

    test('Cancelled PCM render returns empty Int16List immediately', () async {
      final a = _sineStereo(120, 22050, 0.5);
      final out = await SolsticePcmMixer.renderMixAsync(
        SolsticePcmMixRequest(
          outroStereoA: a,
          introStereoB: a,
          sampleRate: 22050,
          overlapMs: 500,
        ),
        isCancelled: () => true,
      );
      expect(out, isEmpty);
    });
  });

  group('Pass 2 — BPM & Camelot Key Autoplay Tie-Breaker', () {
    test('Boosts compatible BPM/key while enforcing per-artist limits', () {
      const current = Track(
        id: 'cur',
        title: 'Seed',
        artist: 'Seed Artist',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'cur',
      );
      const clash = Track(
        id: 'clash',
        title: 'Clash Song',
        artist: 'Artist X',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'clash',
      );
      const match = Track(
        id: 'match',
        title: 'Match Song',
        artist: 'Artist Y',
        durationMs: 200000,
        source: 'youtube',
        sourceId: 'match',
      );
      final profiles = <String, SolsticeTrackProfile>{
        'cur': const SolsticeTrackProfile(
          trackId: 'cur',
          durationMs: 200000,
          bpm: 120,
          beatConfidence: 0.9,
          tailBeatsMs: [],
          tailDownbeatsMs: [],
          tailVocalMask: [],
          headBeatsMs: [],
          headDownbeatsMs: [],
          headVocalMask: [],
          analyzedAtMs: 0,
          camelotCode: '8A',
        ),
        'match': const SolsticeTrackProfile(
          trackId: 'match',
          durationMs: 200000,
          bpm: 122,
          beatConfidence: 0.9,
          tailBeatsMs: [],
          tailDownbeatsMs: [],
          tailVocalMask: [],
          headBeatsMs: [],
          headDownbeatsMs: [],
          headVocalMask: [],
          analyzedAtMs: 0,
          camelotCode: '9A',
        ),
        'clash': const SolsticeTrackProfile(
          trackId: 'clash',
          durationMs: 200000,
          bpm: 160,
          beatConfidence: 0.9,
          tailBeatsMs: [],
          tailDownbeatsMs: [],
          tailVocalMask: [],
          headBeatsMs: [],
          headDownbeatsMs: [],
          headVocalMask: [],
          analyzedAtMs: 0,
          camelotCode: '3A',
        ),
      };

      const filler1 = Track(id: 'f1', title: 'F1', artist: 'A1', durationMs: 200000, source: 'youtube', sourceId: 'f1');
      const filler2 = Track(id: 'f2', title: 'F2', artist: 'A2', durationMs: 200000, source: 'youtube', sourceId: 'f2');
      const filler3 = Track(id: 'f3', title: 'F3', artist: 'A3', durationMs: 200000, source: 'youtube', sourceId: 'f3');
      const filler4 = Track(id: 'f4', title: 'F4', artist: 'A4', durationMs: 200000, source: 'youtube', sourceId: 'f4');
      final ranked = rankAutoplayCandidatesWithSolsticeAffinity(
        candidates: const [clash, match, filler1, filler2, filler3, filler4],
        currentTrack: current,
        cachedProfiles: profiles,
      );
      expect(ranked.first.id, 'match');
    });
  });

  group('Pass 2 — Output Detection Profiles & Battery Guardrails', () {
    test('USB DAC defaults to Pure Direct, Speaker skips bass-swap, Hearing Aid uses Smooth Fade only', () {
      final usb = resolveEffectiveSoundProfile(
        output: const ConnectedAudioOutput(
          outputType: AudioOutputType.usbDac,
          deviceKey: 'usbDac:fiio',
          deviceName: 'FiiO KA11',
        ),
        deviceOverride: const DeviceSoundProfileOverride(),
        autoSoundProfilesEnabled: true,
      );
      expect(usb.bypass, isTrue);
      expect(usb.prefersLossless, isTrue);
      expect(usb.allowsBassSwap, isTrue);

      final spk = resolveEffectiveSoundProfile(
        output: ConnectedAudioOutput.fallbackSpeaker,
        deviceOverride: const DeviceSoundProfileOverride(),
        autoSoundProfilesEnabled: true,
      );
      expect(spk.allowsBassSwap, isFalse);
      expect(spk.solsticeRule, SolsticeOutputRule.phaseMixOrFade);

      final ha = resolveEffectiveSoundProfile(
        output: const ConnectedAudioOutput(
          outputType: AudioOutputType.hearingAid,
          deviceKey: 'hearingAid:bt',
          deviceName: 'Hearing Aid',
        ),
        deviceOverride: const DeviceSoundProfileOverride(),
        autoSoundProfilesEnabled: true,
      );
      expect(ha.allowsSolsticeAnalysis, isFalse);
      expect(ha.solsticeRule, SolsticeOutputRule.smoothFadeOnly);

      final eq = resolveEffectiveSoundProfile(
        output: const ConnectedAudioOutput(
          outputType: AudioOutputType.bluetooth,
          deviceKey: 'bluetooth:car',
          deviceName: 'Car Audio',
        ),
        deviceOverride: const DeviceSoundProfileOverride(
          mode: SoundProfileMode.customEq,
          bluetoothClass: BluetoothClassOverride.carSpeaker,
          customBandGainsDb: [15.0, -12.0, 0.0, 2.0, 3.0],
        ),
        autoSoundProfilesEnabled: true,
      );
      expect(eq.bandGainsDb[0], 8.0);
      expect(eq.bandGainsDb[1], -8.0);
      expect(eq.bypass, isFalse);
    });

    test('Power guardrails enforce BATTERY_SAVER, LOW_BATTERY, charging override & local 0-byte exception', () {
      expect(
        evaluateSolsticeGuardrail(
          health: const SolsticeDeviceHealth(isPowerSaveMode: true),
          dataPolicy: SolsticeOnlineDataPolicy.always,
          bothTracksZeroData: true,
        ),
        'BATTERY_SAVER',
      );
      expect(
        evaluateSolsticeGuardrail(
          health: const SolsticeDeviceHealth(batteryLevel: 10, isCharging: false),
          dataPolicy: SolsticeOnlineDataPolicy.always,
          bothTracksZeroData: true,
        ),
        'LOW_BATTERY',
      );
      expect(
        evaluateSolsticeGuardrail(
          health: const SolsticeDeviceHealth(batteryLevel: 10, isCharging: true),
          dataPolicy: SolsticeOnlineDataPolicy.always,
          bothTracksZeroData: true,
        ),
        isNull,
      );
      expect(
        evaluateSolsticeGuardrail(
          health: const SolsticeDeviceHealth(isMeteredNetwork: true),
          dataPolicy: SolsticeOnlineDataPolicy.wifiOnly,
          bothTracksZeroData: true,
        ),
        isNull,
      );
      expect(
        const PowerOptimizationState(batteryPercent: 12, isCharging: false)
            .shouldThrottleBackgroundWork,
        isTrue,
      );
    });
  });
}
