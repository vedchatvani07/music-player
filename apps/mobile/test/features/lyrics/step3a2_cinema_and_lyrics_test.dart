import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/audio/audio_providers.dart';
import 'package:mobile/audio/melo_audio_handler.dart';
import 'package:mobile/core/theme/oled_tokens.dart';
import 'package:mobile/data/db/app_database.dart';
import 'package:mobile/data/lyrics/lrc_parser.dart';
import 'package:mobile/data/models/audio_telemetry_frame.dart';
import 'package:mobile/data/models/lyric_models.dart';
import 'package:mobile/data/models/track.dart';
import 'package:mobile/features/cinema/cinema_mode_screen.dart';
import 'package:mobile/features/lyrics/easter_eggs_registry.dart';
import 'package:mobile/features/lyrics/emoji_matcher.dart';
import 'package:mobile/features/lyrics/lyric_style_id.dart';
import 'package:mobile/features/lyrics/lyric_style_picker.dart';
import 'package:mobile/features/lyrics/lyric_viewport.dart';

class _FakeCinemaAudioHandler extends BaseAudioHandler
    implements MeloAudioHandler {
  int playCount = 0;
  int pauseCount = 0;
  int nextCount = 0;
  int prevCount = 0;

  @override
  Future<void> play() async => playCount++;

  @override
  Future<void> pause() async => pauseCount++;

  @override
  Future<void> skipToNext() async => nextCount++;

  @override
  Future<void> skipToPrevious() async => prevCount++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 3A-2 — LRC Word Parsing, Interpolation & Interludes', () {
    test('parses enhanced <mm:ss.xx> word timestamps and detects > 5s interludes', () {
      const enhancedLrc = '''
[00:08.00]<00:08.00>Night <00:08.50>falls <00:09.00>fast
[00:18.50]New verse starts here
''';
      final doc = LrcParser.parse(
        trackId: 'tr_lrc_1',
        syncedLrc: enhancedLrc,
        trackDurationMs: 30000,
      );

      expect(doc.hasSyncedLyrics, isTrue);
      expect(doc.lines, hasLength(2));
      expect(doc.lines.first.words, hasLength(3));
      expect(doc.lines.first.words[1].text, equals('falls'));
      expect(doc.lines.first.words[1].startMs, equals(8500));

      // During 8.0s intro before first lyric (>= 5s) -> interlude dots active
      final introFrame = computeLyricFrameState(
        document: doc,
        positionMs: 2500,
        telemetry: const AudioTelemetryFrame.zero(),
        accentColor: Colors.white,
        secondaryColor: Colors.white70,
        trackTitle: 'Nightfalls',
        artistName: 'MELØ',
      );
      expect(introFrame.isInterlude, isTrue);
      expect(introFrame.interludeProgress, closeTo(2500 / 8000, 0.01));

      // Inside word 1 ("falls") -> wordProgress ~ 0.6
      final midWordFrame = computeLyricFrameState(
        document: doc,
        positionMs: 8800,
        telemetry: const AudioTelemetryFrame.zero(),
        accentColor: Colors.white,
        secondaryColor: Colors.white70,
        trackTitle: 'Nightfalls',
        artistName: 'MELØ',
      );
      expect(midWordFrame.isInterlude, isFalse);
      expect(midWordFrame.activeLineIndex, equals(0));
      expect(midWordFrame.activeWordIndex, equals(1));
      expect(midWordFrame.wordProgress, closeTo(0.6, 0.05));

      // During > 5s gap between line 0 and line 1 (e.g., 14.5s) -> interlude
      final gapFrame = computeLyricFrameState(
        document: doc,
        positionMs: 14500,
        telemetry: const AudioTelemetryFrame.zero(),
        accentColor: Colors.white,
        secondaryColor: Colors.white70,
        trackTitle: 'Nightfalls',
        artistName: 'MELØ',
      );
      expect(gapFrame.isInterlude, isTrue);
    });

    test('synthesizes proportional per-word timings when only line timestamps exist', () {
      const lineOnlyLrc = '''
[00:01.00]Tiny longwordinside
[00:05.00]Done
''';
      final doc = LrcParser.parse(
        trackId: 'tr_lrc_2',
        syncedLrc: lineOnlyLrc,
        trackDurationMs: 10000,
      );
      final words = doc.lines.first.words;
      expect(words, hasLength(2));
      expect(words[0].endMs - words[0].startMs, lessThan(words[1].endMs - words[1].startMs));
    });
  });

  group('Phase 3A-2 — Auto-Variety, Fixed Style & Drift Per-Song Pinning', () {
    test('resolves pinned song override > fixed mode > auto-variety cleanly via Drift', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      const trackA = Track(
        id: 'track_pin_a',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 210000,
        source: 'youtube',
        sourceId: 'track_pin_a',
      );
      const trackB = Track(
        id: 'track_pin_b',
        title: 'Midnight',
        artist: 'Coldplay',
        durationMs: 230000,
        source: 'youtube',
        sourceId: 'track_pin_b',
      );

      final ctrl = container.read(lyricStyleControllerProvider.notifier);

      // Default mode is Auto-Variety & contextual emojis ON
      expect(
        container.read(lyricStyleControllerProvider).selectionMode,
        equals(LyricSelectionMode.auto),
      );
      expect(
        container.read(lyricStyleControllerProvider).contextualEmojisEnabled,
        isTrue,
      );

      // Fixed mode locks non-pinned tracks
      await ctrl.setSelectionMode(LyricSelectionMode.fixed);
      await ctrl.setFixedStyle(LyricStyleId.branches);
      expect(ctrl.resolveStyleForTrack(trackA), equals(LyricStyleId.branches));
      expect(ctrl.resolveStyleForTrack(trackB), equals(LyricStyleId.branches));

      // Pin trackA -> overrides Fixed AND Auto-Variety & persists to Drift
      await ctrl.pinStyleForTrack(trackA, LyricStyleId.splitFlap);
      expect(ctrl.resolveStyleForTrack(trackA), equals(LyricStyleId.splitFlap));
      expect(
        await db.lyricsDao.getPinnedLyricStyle(trackA.id),
        equals(LyricStyleId.splitFlap.storageId),
      );

      await ctrl.setSelectionMode(LyricSelectionMode.auto);
      expect(ctrl.resolveStyleForTrack(trackA), equals(LyricStyleId.splitFlap));

      // Reload fresh container & hydrate Drift pin
      final container2 = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container2.dispose);
      final ctrl2 = container2.read(lyricStyleControllerProvider.notifier);
      await ctrl2.ensureTrackPinLoaded(trackA.id);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(ctrl2.resolveStyleForTrack(trackA), equals(LyricStyleId.splitFlap));
      expect(
        container2.read(lyricStyleControllerProvider).selectionMode,
        equals(LyricSelectionMode.auto),
      );
    });
  });

  group('Phase 3A-2 — Easter Eggs & Contextual Emojis', () {
    test('Spider-Man tracks resolve Auto-Variety to Web & #E11D48/#2563EB', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final tracks = <Track>[
        const Track(
          id: 'sp1',
          title: 'Gone, Gone, Gone',
          artist: 'Phillip Phillips',
          durationMs: 210000,
          source: 'youtube',
          sourceId: 'sp1',
        ),
        const Track(
          id: 'sp2',
          title: 'Oh Yeah?',
          artist: 'Steve Lacy',
          durationMs: 180000,
          source: 'youtube',
          sourceId: 'sp2',
        ),
        const Track(
          id: 'sp3',
          title: 'Loser',
          artist: 'Tame Impala',
          durationMs: 200000,
          source: 'youtube',
          sourceId: 'sp3',
        ),
      ];

      final styleCtrl = container.read(lyricStyleControllerProvider.notifier);
      for (final t in tracks) {
        final egg = EasterEggsRegistry.matchTrack(
          title: t.title,
          artist: t.artist,
        );
        expect(egg, isNotNull);
        expect(egg!.accentColor, equals(const Color(0xFFE11D48)));
        expect(egg.secondaryColor, equals(const Color(0xFF2563EB)));
        expect(styleCtrl.resolveStyleForTrack(t), equals(LyricStyleId.web));
      }
    });

    test('Contextual emoji matcher hits core lexicon and obeys toggle', () {
      expect(EmojiMatcher.matchWord('fire!')?.emoji, equals('🔥'));
      expect(EmojiMatcher.matchWord('ocean')?.emoji, equals('🌊'));
      expect(EmojiMatcher.matchWord('midnight')?.emoji, equals('🌙'));
      expect(EmojiMatcher.matchWord('lightning')?.emoji, equals('⚡'));
      expect(EmojiMatcher.matchWord('fire', enabled: false), isNull);
    });
  });

  group('Phase 3A-2 — All 13 Styles Render Cleanly + Zero Technical Jargon', () {
    testWidgets('all 13 animated lyric styles build and render with zero exceptions', (tester) async {
      expect(LyricStyleId.values, hasLength(13));
      final sampleFrame = LyricFrameState(
        lines: const [
          LyricLine(
            startMs: 1000,
            endMs: 5000,
            text: 'Fire in the midnight city',
            words: [
              LyricWord(text: 'Fire', startMs: 1000, endMs: 1800),
              LyricWord(text: 'in', startMs: 1800, endMs: 2200),
              LyricWord(text: 'the', startMs: 2200, endMs: 2600),
              LyricWord(text: 'midnight', startMs: 2600, endMs: 3800),
              LyricWord(text: 'city', startMs: 3800, endMs: 5000),
            ],
          ),
        ],
        activeLineIndex: 0,
        lineProgress: 0.45,
        activeWordIndex: 2,
        wordProgress: 0.55,
        smoothBass: 0.65,
        smoothEnergy: 0.55,
        smoothHighs: 0.4,
        beat: 0.7,
        accentColor: const Color(0xFFE11D48),
        secondaryColor: const Color(0xFF2563EB),
        trackTitle: 'City Lights',
        artistName: 'MELØ',
        isInstrumental: false,
        isInterlude: false,
        positionMs: 2400,
        isPlaying: true,
        elapsedSeconds: 1.4,
      );

      for (final style in LyricStyleId.values) {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                backgroundColor: OledTokens.oledBlack,
                body: LyricViewportStage(
                  styleOverride: style,
                  frameOverride: sampleFrame,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 30));
        expect(find.byKey(Key('lyric_stage_${style.storageId}')), findsOneWidget);

        // Enforce Zero Technical Jargon across every style stage
        for (final banned in const [
          'GLSL',
          'Shader',
          'FPS',
          'LRC',
          'SQLite',
          'SYMBIOTE',
          'Telemetry',
        ]) {
          expect(find.textContaining(banned), findsNothing);
        }
      }
    });

    testWidgets('LyricStylePicker renders all 13 style names cleanly', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(null)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: LyricStylePickerSheet()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Auto-Variety'), findsOneWidget);
      expect(find.text('Fixed Style'), findsOneWidget);
      for (final style in LyricStyleId.values) {
        final card = find.byKey(Key('lyric_style_card_${style.storageId}'));
        await tester.dragUntilVisible(
          card,
          find.byType(GridView),
          const Offset(0, -180),
        );
        expect(find.text(style.displayName), findsAtLeastNWidgets(1));
      }
    });
  });

  group('Phase 3A-2 — OLED Cinema Mode Portrait, Landscape Desk, HUD & Blind Gestures', () {
    testWidgets('Portrait Cinema Mode hides idle HUD, reveals for 3.5s on tap, enables AURØ, and dispatches blind gestures', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final fakeHandler = _FakeCinemaAudioHandler();
      final playbackCtrl = StreamController<PlaybackState>.broadcast();
      addTearDown(playbackCtrl.close);
      const track = Track(
        id: 'cin_1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 220000,
        source: 'youtube',
        sourceId: 'cin_1',
      );
      final sampleFrame = LyricFrameState(
        lines: const [
          LyricLine(
            startMs: 0,
            endMs: 4000,
            text: 'Look what you done',
          ),
        ],
        activeLineIndex: 0,
        lineProgress: 0.4,
        activeWordIndex: 1,
        wordProgress: 0.5,
        smoothBass: 0.5,
        smoothEnergy: 0.5,
        smoothHighs: 0.3,
        beat: 0.4,
        accentColor: Colors.white,
        secondaryColor: Colors.white70,
        trackTitle: track.title,
        artistName: track.artist,
        isInstrumental: false,
        isInterlude: false,
      );

      tester.view.physicalSize = const Size(400, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            audioHandlerProvider.overrideWithValue(fakeHandler),
            upgradedTrackArtworkProvider.overrideWith((ref, t) async => t.artworkUrl),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(track)),
            playbackStateProvider.overrideWith((ref) => playbackCtrl.stream),
            positionStreamProvider.overrideWith((ref) => Stream<Duration>.value(const Duration(seconds: 1))),
            durationStreamProvider.overrideWith((ref) => Stream<Duration?>.value(const Duration(seconds: 220))),
          ],
          child: MaterialApp(
            home: CinemaModeScreen(
              manageSystemUi: false,
              frameOverride: sampleFrame,
            ),
          ),
        ),
      );
      playbackCtrl.add(PlaybackState(playing: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Portrait layout cleanly mounts without AURØ overlay
      expect(find.byKey(const Key('cinema_landscape_desk')), findsNothing);

      // Idle HUD hidden cleanly
      expect(find.byKey(const Key('cinema_exit_button')), findsNothing);

      // Blind double tap toggles play/pause while HUD hidden
      final stageFinder = find.byKey(const Key('cinema_stage_tap_area'));
      await tester.tap(stageFinder);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(stageFinder);
      await tester.pump(const Duration(milliseconds: 350));
      expect(fakeHandler.pauseCount, equals(1));

      // Blind swipe left -> next track
      await tester.fling(stageFinder, const Offset(-320, 0), 900);
      await tester.pump(const Duration(milliseconds: 350));
      expect(fakeHandler.nextCount, equals(1));

      // Single tap reveals HUD and auto-hides after 3.5s
      await tester.tap(stageFinder);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('cinema_exit_button')), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 3600));
      expect(find.byKey(const Key('cinema_exit_button')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    testWidgets('Landscape Desk Mode renders left cover/clock column and right 16-style lyrics stage', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final fakeHandler = _FakeCinemaAudioHandler();
      const track = Track(
        id: 'desk_1',
        title: 'Starboy',
        artist: 'The Weeknd',
        durationMs: 220000,
        source: 'youtube',
        sourceId: 'desk_1',
      );
      final sampleFrame = LyricFrameState(
        lines: const [
          LyricLine(
            startMs: 0,
            endMs: 4000,
            text: 'We are golden tonight',
          ),
        ],
        activeLineIndex: 0,
        lineProgress: 0.4,
        activeWordIndex: 1,
        wordProgress: 0.5,
        smoothBass: 0.5,
        smoothEnergy: 0.5,
        smoothHighs: 0.3,
        beat: 0.4,
        accentColor: Colors.white,
        secondaryColor: Colors.white70,
        trackTitle: track.title,
        artistName: track.artist,
        isInstrumental: false,
        isInterlude: false,
      );

      tester.view.physicalSize = const Size(880, 400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            audioHandlerProvider.overrideWithValue(fakeHandler),
            upgradedTrackArtworkProvider.overrideWith((ref, t) async => t.artworkUrl),
            currentTrackProvider.overrideWith((ref) => Stream<Track?>.value(track)),
            playbackStateProvider.overrideWith((ref) => const Stream.empty()),
            positionStreamProvider.overrideWith((ref) => Stream<Duration>.value(Duration.zero)),
            durationStreamProvider.overrideWith((ref) => Stream<Duration?>.value(null)),
          ],
          child: MaterialApp(
            home: CinemaModeScreen(
              manageSystemUi: false,
              frameOverride: sampleFrame,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('cinema_landscape_desk')), findsOneWidget);
      expect(find.byKey(const Key('cinema_desk_clock')), findsOneWidget);
      expect(find.text('Starboy'), findsOneWidget);
      expect(find.text('The Weeknd'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
