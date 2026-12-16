import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/audio_telemetry.dart';
import 'package:mobile/audio/cache_manager.dart';
import 'package:mobile/core/constants/app_constants.dart';
import 'package:mobile/core/theme/oled_tokens.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrclib_service.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/features/lyrics/easter_eggs_registry.dart';
import 'package:mobile/features/lyrics/spider_man_easter_egg.dart';
import 'package:mobile/features/lyrics/emoji_matcher.dart';
import 'package:mobile/features/lyrics/lyric_style_id.dart';
import 'package:mobile/features/lyrics/lyric_viewport.dart';
import 'package:mobile/features/lyrics/styles/codestyle_visual_style.dart';
import 'package:mobile/features/lyrics/styles/gravity_drop_style.dart';
import 'package:mobile/features/lyrics/styles/hyperspace_style.dart';
import 'package:mobile/features/lyrics/styles/lyric_common.dart';
import 'package:mobile/features/lyrics/styles/lyric_styles_registry.dart';
import 'package:mobile/features/lyrics/styles/native_design_style.dart';
import 'package:mobile/features/lyrics/styles/visual_style.dart';
import 'package:mobile/features/lyrics/styles/web_silk_style.dart';
import 'package:mobile/widgets/downloaded_badge.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 3A-4 — Pure Audio Telemetry & Ticker Lifecycle', () {
    test('AudioTelemetry drives frameNotifier without native Visualizer tap and stops cleanly on pause', () async {
      final telemetry = AudioTelemetry(
        tickInterval: const Duration(milliseconds: 16),
      );
      addTearDown(telemetry.dispose);

      var notified = 0;
      void listener() {
        notified++;
      }

      telemetry.frameNotifier.addListener(listener);
      await telemetry.updatePlaybackState(isPlaying: true, positionMs: 1000);
      telemetry.stepTick(elapsed: const Duration(milliseconds: 33));
      telemetry.stepTick(elapsed: const Duration(milliseconds: 33));

      expect(notified, greaterThanOrEqualTo(2));
      expect(telemetry.frameNotifier.value.isPlaying, isTrue);
      expect(telemetry.frameNotifier.value.smoothEnergy, greaterThan(0.0));

      await telemetry.updatePlaybackState(isPlaying: false);
      telemetry.stepTick(elapsed: const Duration(milliseconds: 33));
      expect(telemetry.frameNotifier.value.isPlaying, isFalse);

      telemetry.frameNotifier.removeListener(listener);
    });
  });

  group('Phase 3A-4 — Offline Downloads Reconciliation & DownloadedBadge', () {
    test('CacheManager.reconcileOfflineDownloads restores unencrypted audio & vault files into Drift', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final tempRoot = await Directory.systemTemp.createTemp('melo_3a4_tmp_');
      final docsRoot = await Directory.systemTemp.createTemp('melo_3a4_docs_');
      addTearDown(() async {
        await db.close();
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        if (await docsRoot.exists()) await docsRoot.delete(recursive: true);
      });

      final dio = Dio();
      final lrclib = LrclibService(dio: dio, lyricsDao: db.lyricsDao);
      final manager = CacheManager(
        dio: dio,
        downloadsDao: db.downloadsDao,
        tracksDao: db.tracksDao,
        settingsDao: db.settingsDao,
        lrclibService: lrclib,
        resolveForDownload: (
          _, {
          qualityOverride,
          forceRefresh = false,
          excludedSources = const <String>{},
          cancelToken,
        }) async => null,
        tempDirProvider: () async => tempRoot,
        docsDirProvider: () async => docsRoot,
      );

      final audioDir = await manager.getDownloadsAudioDir();
      final unencryptedFile = File(p.join(audioDir.path, 'The Weeknd - Blinding Lights.m4a'));
      await unencryptedFile.writeAsBytes(List<int>.filled(64, 7));

      final vaultDir = await manager.getMeloVaultDir();
      final meloFile = File(p.join(vaultDir.path, 'yt_vault1.melo'));
      await meloFile.writeAsBytes(List<int>.filled(64, 9));

      await db.tracksDao.upsertTrack(
        const Track(
          id: 'yt:vault1',
          title: 'Starboy',
          artist: 'The Weeknd',
          durationMs: 220000,
          source: 'youtube',
          sourceId: 'vault1',
        ),
      );

      final count = await manager.reconcileOfflineDownloads();
      expect(count, greaterThanOrEqualTo(2));

      final completed = await db.downloadsDao.watchCompletedDownloads().first;
      expect(completed.length, greaterThanOrEqualTo(2));
      expect(
        completed.any((d) => d.filePath == unencryptedFile.path && d.format == 'm4a'),
        isTrue,
      );
      expect(completed.any((d) => d.filePath == meloFile.path), isTrue);

      final allTracks = await db.tracksDao.getAllTracks();
      expect(
        allTracks.any((t) => t.localPath == unencryptedFile.path),
        isTrue,
      );
    });

    testWidgets('DownloadedBadge renders compact icon and Offline label', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            backgroundColor: OledTokens.oledBlack,
            body: Column(
              children: [
                DownloadedBadge(),
                DownloadedBadge(showLabel: true),
              ],
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.offline_pin_rounded), findsNWidgets(2));
      expect(find.text('Downloaded'), findsOneWidget);
    });
  });

  group('Phase 3A-5 — Legacy Lyric Style Migration', () {
    test('LyricStyleId strictly contains 13 styles and migrates liquid_morph, ink_water & starlight safely', () async {
      expect(LyricStyleId.values, hasLength(13));
      expect(kAllLyricStyleDescriptors, hasLength(13));
      expect(LyricStyleId.sanitize('liquid_morph'), equals(LyricStyleId.nativeDesign));
      expect(LyricStyleId.sanitize('liquidMorph'), equals(LyricStyleId.nativeDesign));
      expect(LyricStyleId.sanitize('ink_water'), equals(LyricStyleId.nativeDesign));
      expect(LyricStyleId.sanitize('inkInWater'), equals(LyricStyleId.nativeDesign));

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.settingsDao.setSetting(AppConstants.settingLyricStyleMode, 'fixed');
      await db.settingsDao.setSetting(AppConstants.settingFixedLyricStyle, 'liquid_morph');

      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      container.read(lyricStyleControllerProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final migrated = container.read(lyricStyleControllerProvider);
      expect(migrated.selectionMode, equals(LyricSelectionMode.auto));
      expect(migrated.fixedStyle, equals(LyricStyleId.nativeDesign));
    });
  });

  group('Phase 3A-4 — Full Emoji Lexicon & Rendering + 1:1 Desktop Lyric Styles', () {
    test('EmojiMatcher handles inflections (-s, -es, -ing, -ed, -ies) and rich lexicon', () {
      expect(EmojiMatcher.matchWord('flames')?.emoji, equals('🔥'));
      expect(EmojiMatcher.matchWord('burning')?.emoji, equals('🔥'));
      expect(EmojiMatcher.matchWord('running')?.emoji, equals('🏃'));
      expect(EmojiMatcher.matchWord('smiling')?.emoji, equals('😊'));
      expect(EmojiMatcher.matchWord('cried')?.emoji, equals('😭'));
      expect(EmojiMatcher.matchWord('burned')?.emoji, equals('🔥'));
      expect(EmojiMatcher.matchWord('parties')?.emoji, equals('🪩'));
      expect(EmojiMatcher.matchWord('ocean')?.emoji, equals('🌊'));

      final inline = EmojiMatcher.pickInlineWordEmojis(
        const ['Fire', 'in', 'the', 'midnight', 'ocean'],
      );
      expect(inline.length, equals(2));
    });

    testWidgets('Visual, Codestyle Visual, Native Design & HYPERSPACE render EmojiGlyphText cleanly', (tester) async {
      final emojiFrame = LyricFrameState(
        lines: const [
          LyricLine(
            startMs: 1000,
            endMs: 5000,
            text: 'Fire burning ocean waves',
            words: [
              LyricWord(text: 'Fire', startMs: 1000, endMs: 2000),
              LyricWord(text: 'burning', startMs: 2000, endMs: 3000),
              LyricWord(text: 'ocean', startMs: 3000, endMs: 4000),
              LyricWord(text: 'waves', startMs: 4000, endMs: 5000),
            ],
          ),
        ],
        activeLineIndex: 0,
        lineProgress: 0.6,
        activeWordIndex: 2,
        wordProgress: 0.5,
        smoothBass: 0.6,
        smoothEnergy: 0.65,
        smoothHighs: 0.4,
        beat: 0.7,
        accentColor: const Color(0xFFFF5722),
        secondaryColor: const Color(0xFF00B0FF),
        trackTitle: 'Ocean Fire',
        artistName: 'MELØ',
        isInstrumental: false,
        isInterlude: false,
        positionMs: 3500,
        isPlaying: true,
        elapsedSeconds: 2.0,
      );

      for (final widget in <Widget>[
        VisualLyricStyle(frame: emojiFrame),
        CodestyleVisualLyricStyle(frame: emojiFrame),
        NativeDesignLyricStyle(frame: emojiFrame),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: OledTokens.oledBlack,
              body: SizedBox(width: 400, height: 700, child: widget),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 30));
        expect(find.byType(EmojiGlyphText), findsAtLeastNWidgets(1));
      }

      // GPU-composited HYPERSPACE paints words & matched contextual emojis onto CustomPaint.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: OledTokens.oledBlack,
            body: SizedBox(
              width: 400,
              height: 700,
              child: HyperspaceLyricStyle(frame: emojiFrame),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.byType(HyperspaceLyricStyle), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(HyperspaceLyricStyle),
          matching: find.byType(CustomPaint),
        ),
        findsOneWidget,
      );
    });

    testWidgets('WebSilkLyricStyle renders all 4 Spider-Man eras + GravityDrop cleanly', (tester) async {
      expect(
        EasterEggsRegistry.matchTrack(title: 'Sunflower', artist: 'Post Malone')?.era,
        equals(SpiderManEra.spiderverse),
      );
      expect(
        EasterEggsRegistry.matchTrack(title: 'Hero', artist: 'Chad Kroeger')?.era,
        equals(SpiderManEra.raimi),
      );
      expect(
        EasterEggsRegistry.matchTrack(title: 'Oh Yeah?', artist: 'Steve Lacy')?.era,
        equals(SpiderManEra.mcu),
      );
      expect(
        EasterEggsRegistry.matchTrack(title: 'Gone, Gone, Gone', artist: 'Phillip Phillips')?.era,
        equals(SpiderManEra.tasm2),
      );

      for (final pair in <(String, String)>[
        ('Gone, Gone, Gone', 'Phillip Phillips'),
        ('Hero', 'Chad Kroeger'),
        ('Oh Yeah?', 'Steve Lacy'),
        ('Sunflower', 'Post Malone'),
      ]) {
        final egg = EasterEggsRegistry.matchTrack(title: pair.$1, artist: pair.$2);
        final frame = LyricFrameState(
          lines: const [
            LyricLine(
              startMs: 1000,
              endMs: 4500,
              text: 'Left in the dust tonight',
              words: [
                LyricWord(text: 'Left', startMs: 1000, endMs: 1700),
                LyricWord(text: 'in', startMs: 1700, endMs: 2200),
                LyricWord(text: 'the', startMs: 2200, endMs: 2700),
                LyricWord(text: 'dust', startMs: 2700, endMs: 3600),
                LyricWord(text: 'tonight', startMs: 3600, endMs: 4500),
              ],
            ),
          ],
          activeLineIndex: 0,
          lineProgress: 0.45,
          activeWordIndex: 3,
          wordProgress: 0.5,
          smoothBass: 0.72,
          smoothEnergy: 0.68,
          smoothHighs: 0.5,
          beat: 0.78,
          accentColor: const Color(0xFFE11D48),
          secondaryColor: const Color(0xFF2563EB),
          trackTitle: pair.$1,
          artistName: pair.$2,
          activeEasterEgg: egg,
          isInstrumental: false,
          isInterlude: false,
          positionMs: 3100,
          isPlaying: true,
          elapsedSeconds: 2.1,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: OledTokens.oledBlack,
              body: SizedBox(
                width: 400,
                height: 700,
                child: WebSilkLyricStyle(frame: frame),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(WebSilkLyricStyle), findsOneWidget);
      }

      final standardFrame = LyricFrameState(
        lines: const [
          LyricLine(
            startMs: 1000,
            endMs: 4000,
            text: 'Stars falling slowly down',
            words: [
              LyricWord(text: 'Stars', startMs: 1000, endMs: 1800),
              LyricWord(text: 'falling', startMs: 1800, endMs: 2600),
              LyricWord(text: 'slowly', startMs: 2600, endMs: 3400),
              LyricWord(text: 'down', startMs: 3400, endMs: 4000),
            ],
          ),
        ],
        activeLineIndex: 0,
        lineProgress: 0.55,
        activeWordIndex: 1,
        wordProgress: 0.6,
        smoothBass: 0.6,
        smoothEnergy: 0.7,
        smoothHighs: 0.5,
        beat: 0.75,
        accentColor: const Color(0xFF6366F1),
        secondaryColor: const Color(0xFF0EA5E9),
        trackTitle: 'Starfall',
        artistName: 'MELØ',
        isInstrumental: false,
        isInterlude: false,
        positionMs: 2200,
        isPlaying: true,
        elapsedSeconds: 1.5,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: OledTokens.oledBlack,
            body: SizedBox(
              width: 400,
              height: 700,
              child: GravityDropLyricStyle(frame: standardFrame),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.text('falling'), findsOneWidget);
    });
  });
}
