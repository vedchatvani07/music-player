import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';

import '../../audio/audio_providers.dart';
import '../../audio/melo_audio_handler.dart';
import '../../core/color/palette_extractor.dart';
import '../../core/utils/track_normalization.dart';
import '../../data/db/daos/discovery_dao.dart';
import '../../data/db/daos/settings_dao.dart';
import '../../data/lyrics/lrclib_service.dart';
import '../../data/models/lyric_models.dart';
import '../../data/models/track.dart';
import '../../data/providers/stream_resolver.dart';
import '../../data/services/discovery_language_guard.dart';
import '../../data/services/discovery_paradise_service.dart';
import 'dig_chorus_detector.dart';

/// Mode currently powering a Reel's audio and lyric synchronization.
enum DigReelAudioMode {
  loading,
  fullStreamSynced,
  fullStreamHook,
  deezerPreview,
  failed,
}

/// Prepared metadata cached per Reel (`trackId`) for instant rendering & sync.
@immutable
class DigReelMeta {
  const DigReelMeta({
    this.lyrics,
    this.palette,
    this.chorusStartMs = 0,
    this.plainExcerpt = const <String>[],
    this.audioMode = DigReelAudioMode.loading,
  });

  final LyricsDocument? lyrics;
  final ExtractedPalette? palette;
  final int chorusStartMs;
  final List<String> plainExcerpt;
  final DigReelAudioMode audioMode;

  bool get isSyncedFullStream =>
      audioMode == DigReelAudioMode.fullStreamSynced &&
      lyrics != null &&
      lyrics!.hasSyncedLyrics &&
      lyrics!.lines.isNotEmpty;

  DigReelMeta copyWith({
    LyricsDocument? lyrics,
    ExtractedPalette? palette,
    int? chorusStartMs,
    List<String>? plainExcerpt,
    DigReelAudioMode? audioMode,
  }) {
    return DigReelMeta(
      lyrics: lyrics ?? this.lyrics,
      palette: palette ?? this.palette,
      chorusStartMs: chorusStartMs ?? this.chorusStartMs,
      plainExcerpt: plainExcerpt ?? this.plainExcerpt,
      audioMode: audioMode ?? this.audioMode,
    );
  }
}

/// Immutable state emitted by [DigFeedController].
@immutable
class DigFeedState {
  const DigFeedState({
    this.deck = const <DiscoveryTrackCandidate>[],
    this.currentIndex = 0,
    this.isInitialLoading = false,
    this.isAppending = false,
    this.isPlaying = false,
    this.isUserPaused = false,
    this.isHoldingPause = false,
    this.lyricsEnabled = true,
    this.autoScrollEnabled = false,
    this.autoAdvanceNonce = 0,
    this.activePositionMs = 0,
    this.activeHookDurationMs = 30000,
    this.activeHookStartMs = 0,
    this.activeAudioMode = DigReelAudioMode.loading,
    this.metaByTrackId = const <String, DigReelMeta>{},
    this.activeQuery = const UnheardTunerQuery(
      language: DiscoveryLanguage.any,
      era: DiscoveryEra.any,
      limit: 12,
    ),
    this.activeVibeLabel = 'For You',
  });

  final List<DiscoveryTrackCandidate> deck;
  final int currentIndex;
  final bool isInitialLoading;
  final bool isAppending;
  final bool isPlaying;
  final bool isUserPaused;
  final bool isHoldingPause;
  final bool lyricsEnabled;
  final bool autoScrollEnabled;
  final int autoAdvanceNonce;
  final int activePositionMs;
  final int activeHookDurationMs;
  final int activeHookStartMs;
  final DigReelAudioMode activeAudioMode;
  final Map<String, DigReelMeta> metaByTrackId;
  final UnheardTunerQuery activeQuery;
  final String activeVibeLabel;

  DiscoveryTrackCandidate? get currentCandidate =>
      (currentIndex >= 0 && currentIndex < deck.length)
          ? deck[currentIndex]
          : null;

  double get hookProgress {
    if (activeHookDurationMs <= 0) return 0.0;
    final elapsed = activeAudioMode == DigReelAudioMode.deezerPreview
        ? activePositionMs
        : (activePositionMs - activeHookStartMs);
    return (elapsed / activeHookDurationMs).clamp(0.0, 1.0);
  }

  DigFeedState copyWith({
    List<DiscoveryTrackCandidate>? deck,
    int? currentIndex,
    bool? isInitialLoading,
    bool? isAppending,
    bool? isPlaying,
    bool? isUserPaused,
    bool? isHoldingPause,
    bool? lyricsEnabled,
    bool? autoScrollEnabled,
    int? autoAdvanceNonce,
    int? activePositionMs,
    int? activeHookDurationMs,
    int? activeHookStartMs,
    DigReelAudioMode? activeAudioMode,
    Map<String, DigReelMeta>? metaByTrackId,
    UnheardTunerQuery? activeQuery,
    String? activeVibeLabel,
  }) {
    return DigFeedState(
      deck: deck ?? this.deck,
      currentIndex: currentIndex ?? this.currentIndex,
      isInitialLoading: isInitialLoading ?? this.isInitialLoading,
      isAppending: isAppending ?? this.isAppending,
      isPlaying: isPlaying ?? this.isPlaying,
      isUserPaused: isUserPaused ?? this.isUserPaused,
      isHoldingPause: isHoldingPause ?? this.isHoldingPause,
      lyricsEnabled: lyricsEnabled ?? this.lyricsEnabled,
      autoScrollEnabled: autoScrollEnabled ?? this.autoScrollEnabled,
      autoAdvanceNonce: autoAdvanceNonce ?? this.autoAdvanceNonce,
      activePositionMs: activePositionMs ?? this.activePositionMs,
      activeHookDurationMs: activeHookDurationMs ?? this.activeHookDurationMs,
      activeHookStartMs: activeHookStartMs ?? this.activeHookStartMs,
      activeAudioMode: activeAudioMode ?? this.activeAudioMode,
      metaByTrackId: metaByTrackId ?? this.metaByTrackId,
      activeQuery: activeQuery ?? this.activeQuery,
      activeVibeLabel: activeVibeLabel ?? this.activeVibeLabel,
    );
  }
}

/// Dual-deck ping-pong endless Reels engine for MELØ's `Dig` tab.
///
/// Key guarantees:
/// - **Isolated audio focus:** Both preview decks run without stealing or
///   interrupting Android audio focus from each other or [MeloAudioHandler].
/// - **4-Layer Anti-Rate-Limit Shield:** `400ms` settle debounce, automatic
///   Fast-Browse Mode (`>= 3` swipes in `5s` → Deezer previews only), `2.5s`
///   dwell gate for standby pre-buffering, and tight ExoPlayer preview buffers.
/// - **Battery & Auto-Scroll guards:** Pauses after `15` consecutive untouched
///   auto-scrolls OR `60s` looping the same reel when Auto-Scroll is off.
/// - **Query-scoped warm cache:** Custom tuner queries never hydrate stale
///   `For You` tracks.
class DigFeedController extends StateNotifier<DigFeedState> {
  DigFeedController({
    required this._service,
    required this._discoveryDao,
    required this._settingsDao,
    required this._streamResolver,
    required this._lrclibService,
    required this._mainHandler,
  }) : super(const DigFeedState()) {
    _bindDeckListeners(_deckA, isA: true);
    _bindDeckListeners(_deckB, isA: false);
    unawaited(_loadAutoScrollPreference());
  }

  static const String _prefAutoScrollKey = 'dig_auto_scroll_enabled';
  static const int _lowWaterThreshold = 5;
  static const int _hookLoopDurationMs = 30000;
  static const int _positiveListenThresholdMs = 10000;
  static const int _negativeSwipeThresholdMs = 2000;
  static const int _settleDebounceMs = 400;
  static const int _prebufferDwellMs = 2500;
  static const int _fastBrowseWindowMs = 5000;
  static const int _fastBrowseExitDwellMs = 1500;
  static const int _maxConsecutiveAutoScrolls = 15;
  static const int _idleLoopBatteryCapMs = 60000;

  static AudioLoadConfiguration _buildPreviewLoadConfig() {
    return const AudioLoadConfiguration(
      androidLoadControl: AndroidLoadControl(
        minBufferDuration: Duration(seconds: 6),
        maxBufferDuration: Duration(seconds: 12),
        bufferForPlaybackDuration: Duration(milliseconds: 800),
        bufferForPlaybackAfterRebufferDuration: Duration(milliseconds: 1500),
        prioritizeTimeOverSizeThresholds: true,
      ),
    );
  }

  final DiscoveryParadiseService _service;
  final DiscoveryDao _discoveryDao;
  final SettingsDao _settingsDao;
  final StreamResolver _streamResolver;
  final LrclibService _lrclibService;
  final MeloAudioHandler? _mainHandler;

  final AudioPlayer _deckA = AudioPlayer(
    handleInterruptions: false,
    androidApplyAudioAttributes: false,
    handleAudioSessionActivation: false,
    audioLoadConfiguration: _buildPreviewLoadConfig(),
  );
  final AudioPlayer _deckB = AudioPlayer(
    handleInterruptions: false,
    androidApplyAudioAttributes: false,
    handleAudioSessionActivation: false,
    audioLoadConfiguration: _buildPreviewLoadConfig(),
  );
  bool _activeIsA = true;
  bool _disposed = false;
  bool _isTabActive = false;

  AudioPlayer get _activeDeck => _activeIsA ? _deckA : _deckB;
  AudioPlayer get _standbyDeck => _activeIsA ? _deckB : _deckA;

  String? _standbyPreparedTrackId;
  DigReelAudioMode _standbyAudioMode = DigReelAudioMode.loading;
  int _standbyHookStartMs = 0;
  int _standbyHookDurationMs = _hookLoopDurationMs;

  int _playbackGen = 0;
  int _laneIndex = 0;
  int _activeIndexEnteredAtMs = 0;
  int _activeStartPosMs = 0;
  int _activeLoopEndMs = _hookLoopDurationMs;
  bool _positiveRecordedForCurrent = false;
  bool _fastBrowseMode = false;
  int _consecutiveAutoScrolls = 0;
  bool _autoAdvanceEmittedForCurrent = false;

  Timer? _settleDebounceTimer;
  Timer? _prebufferDwellTimer;
  Timer? _fastBrowseExitTimer;
  Timer? _idleLoopTimer;

  CancelToken? _fetchToken;
  CancelToken? _activeResolveToken;
  CancelToken? _standbyResolveToken;

  StreamSubscription<Duration>? _posSubA;
  StreamSubscription<Duration>? _posSubB;
  StreamSubscription<PlayerState>? _stateSubA;
  StreamSubscription<PlayerState>? _stateSubB;

  final List<int> _recentSwipeMs = <int>[];
  final Set<String> _sessionSeenKeys = <String>{};
  final List<String> _boostedSeedArtists = <String>[];
  final List<String> _boostedVideoIds = <String>[];
  final Set<String> _rejectedArtistKeys = <String>{};

  Future<void> _loadAutoScrollPreference() async {
    try {
      final enabled = await _settingsDao.getBoolSetting(
        _prefAutoScrollKey,
        defaultValue: false,
      );
      if (!_disposed && enabled != state.autoScrollEnabled) {
        state = state.copyWith(autoScrollEnabled: enabled);
      }
    } catch (_) {}
  }

  Future<void> toggleAutoScroll() async {
    if (_disposed) return;
    final next = !state.autoScrollEnabled;
    _consecutiveAutoScrolls = 0;
    state = state.copyWith(autoScrollEnabled: next);
    if (next) {
      _idleLoopTimer?.cancel();
    } else if (_isTabActive && state.isPlaying && !state.isUserPaused) {
      _armIdleLoopTimer();
    }
    try {
      await _settingsDao.setBoolSetting(_prefAutoScrollKey, next);
    } catch (_) {}
  }

  void _armIdleLoopTimer() {
    _idleLoopTimer?.cancel();
    if (state.autoScrollEnabled || !_isTabActive || state.isUserPaused) return;
    _idleLoopTimer = Timer(const Duration(milliseconds: _idleLoopBatteryCapMs), () {
      if (_disposed || !_isTabActive || state.autoScrollEnabled) return;
      state = state.copyWith(isPlaying: false, isUserPaused: true);
      unawaited(_activeDeck.pause());
    });
  }

  void _cancelFlowTimers() {
    _settleDebounceTimer?.cancel();
    _settleDebounceTimer = null;
    _prebufferDwellTimer?.cancel();
    _prebufferDwellTimer = null;
    _fastBrowseExitTimer?.cancel();
    _fastBrowseExitTimer = null;
    _idleLoopTimer?.cancel();
    _idleLoopTimer = null;
  }

  void _recordSwipeForShield() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _recentSwipeMs.add(now);
    if (_recentSwipeMs.length > 5) {
      _recentSwipeMs.removeAt(0);
    }
    final recentCount = _recentSwipeMs
        .where((ts) => now - ts <= _fastBrowseWindowMs)
        .length;
    if (recentCount >= 3) {
      _fastBrowseMode = true;
    }
    _fastBrowseExitTimer?.cancel();
    if (_fastBrowseMode) {
      _fastBrowseExitTimer = Timer(
        const Duration(milliseconds: _fastBrowseExitDwellMs),
        () {
          if (_disposed) return;
          _fastBrowseMode = false;
          final cur = state.currentCandidate;
          if (_isTabActive && !state.isUserPaused && cur != null) {
            unawaited(_ensureMetaLoaded(cur, allowOnlineLyrics: true));
            _schedulePrebufferAfterDwell(_playbackGen);
          }
        },
      );
    }
  }

  void _handleReelHookFinished() {
    if (_disposed || !_isTabActive || state.isUserPaused || state.isHoldingPause) {
      return;
    }
    if (state.autoScrollEnabled) {
      if (_autoAdvanceEmittedForCurrent) return;
      final nextIndex = state.currentIndex + 1;
      if (nextIndex >= state.deck.length) {
        unawaited(_appendNextBatch());
        unawaited(_activeDeck.seek(Duration(milliseconds: _activeStartPosMs)));
        return;
      }
      _consecutiveAutoScrolls++;
      if (_consecutiveAutoScrolls >= _maxConsecutiveAutoScrolls) {
        // Sleep guard after 15 consecutive untouched auto-scrolls.
        _consecutiveAutoScrolls = 0;
        state = state.copyWith(isPlaying: false, isUserPaused: true);
        unawaited(_activeDeck.pause());
        return;
      }
      _autoAdvanceEmittedForCurrent = true;
      state = state.copyWith(autoAdvanceNonce: state.autoAdvanceNonce + 1);
      return;
    }
    unawaited(_activeDeck.seek(Duration(milliseconds: _activeStartPosMs)));
    unawaited(_activeDeck.play());
  }

  void _bindDeckListeners(AudioPlayer deck, {required bool isA}) {
    final posSub = deck.positionStream.listen((pos) {
      if (_disposed || !_isTabActive || _activeIsA != isA) return;
      final ms = pos.inMilliseconds;
      if ((ms - state.activePositionMs).abs() >= 120 || ms == 0) {
        state = state.copyWith(activePositionMs: ms);
      }

      if (!_positiveRecordedForCurrent) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (_activeIndexEnteredAtMs > 0 &&
            nowMs - _activeIndexEnteredAtMs >= _positiveListenThresholdMs) {
          final current = state.currentCandidate;
          if (current != null) {
            _positiveRecordedForCurrent = true;
            recordPositiveSignal(current.track);
          }
        }
      }

      if (state.isPlaying &&
          !state.isUserPaused &&
          !state.isHoldingPause &&
          _activeLoopEndMs > _activeStartPosMs + 5000 &&
          ms >= _activeLoopEndMs) {
        _handleReelHookFinished();
      }
    });
    final stateSub = deck.playerStateStream.listen((ps) {
      if (_disposed || _activeIsA != isA) return;
      if (ps.processingState == ProcessingState.completed &&
          _isTabActive &&
          !state.isUserPaused &&
          !state.isHoldingPause) {
        _handleReelHookFinished();
      }
    });
    if (isA) {
      _posSubA = posSub;
      _stateSubA = stateSub;
    } else {
      _posSubB = posSub;
      _stateSubB = stateSub;
    }
  }

  /// Called when switching into or out of the `Dig` shell branch (`1`).
  Future<void> setTabActive(
    bool active, {
    List<DiscoveryTrackCandidate>? seededCandidates,
    UnheardTunerQuery? seededQuery,
  }) async {
    if (_disposed) return;
    _isTabActive = active;
    if (!active) {
      await pauseAndStopAll();
      return;
    }

    try {
      await _mainHandler?.pause();
    } catch (_) {}

    if (seededCandidates != null && seededCandidates.isNotEmpty) {
      await applySeededDeck(seededCandidates, query: seededQuery);
      return;
    }
    if (seededQuery != null &&
        seededQuery.cacheProfileKey != state.activeQuery.cacheProfileKey) {
      await applyQuery(seededQuery, vibeLabel: _labelForQuery(seededQuery));
      return;
    }
    if (state.deck.isEmpty) {
      await bootstrapInitialDeck();
    } else if (!state.isUserPaused) {
      await _playCurrentReel();
    }
  }

  static String labelForQuery(UnheardTunerQuery q) => _labelForQuery(q);

  static String _labelForQuery(UnheardTunerQuery q) {
    if (q.seedArtists.isNotEmpty) {
      return q.seedArtists.length == 1
          ? q.seedArtists.first
          : '${q.seedArtists.first} +${q.seedArtists.length - 1}';
    }
    if (q.language == DiscoveryLanguage.hindi && q.moods.contains('Indie')) {
      return 'Hindi + Indie';
    }
    if (q.language != DiscoveryLanguage.any) return q.language.label;
    if (q.era == DiscoveryEra.deepCuts) return 'Deep Cuts';
    if (q.moods.isNotEmpty) return q.moods.first;
    return 'For You';
  }

  /// Immediately loads pre-fetched candidates handed off from Home's `Dig` button.
  Future<void> applySeededDeck(
    List<DiscoveryTrackCandidate> candidates, {
    UnheardTunerQuery? query,
  }) async {
    if (_disposed || candidates.isEmpty) return;
    _cancelFlowTimers();
    await _stopAndCancelDecks();
    _sessionSeenKeys.clear();
    for (final c in candidates) {
      final k = canonicalTrackLookupKey(c.track.title, c.track.artist);
      if (k.isNotEmpty) _sessionSeenKeys.add(k);
    }
    _laneIndex = 0;
    _consecutiveAutoScrolls = 0;
    final nextQuery = query ?? state.activeQuery;
    if (query != null && query.cacheProfileKey != state.activeQuery.cacheProfileKey) {
      _boostedSeedArtists.clear();
      _boostedVideoIds.clear();
    }
    state = state.copyWith(
      deck: List<DiscoveryTrackCandidate>.unmodifiable(candidates),
      currentIndex: 0,
      isInitialLoading: false,
      isUserPaused: false,
      activeQuery: nextQuery,
      activeVibeLabel: _labelForQuery(nextQuery),
      activePositionMs: 0,
    );
    unawaited(_service.saveDigWarmCache(candidates, query: nextQuery));
    if (_isTabActive) {
      await _playCurrentReel();
    }
    if (candidates.length <= _lowWaterThreshold + 2) {
      unawaited(_appendNextBatch(fastFirstPass: true));
    }
  }

  /// Fast-first startup scoped strictly to [state.activeQuery] so custom
  /// queries never hydrate stale `For You` tracks.
  Future<void> bootstrapInitialDeck() async {
    if (_disposed) return;
    final q = state.activeQuery;
    state = state.copyWith(isInitialLoading: true, isUserPaused: false);
    final warm = await _service.getDigWarmCache(query: q);
    if (_disposed) return;
    if (warm.isNotEmpty && state.deck.isEmpty) {
      for (final c in warm) {
        final k = canonicalTrackLookupKey(c.track.title, c.track.artist);
        if (k.isNotEmpty) _sessionSeenKeys.add(k);
      }
      state = state.copyWith(
        deck: List<DiscoveryTrackCandidate>.unmodifiable(warm),
        currentIndex: 0,
        isInitialLoading: false,
      );
      if (_isTabActive) {
        unawaited(_playCurrentReel());
      }
      unawaited(_appendNextBatch(fastFirstPass: true));
      return;
    }

    await _appendNextBatch(fastFirstPass: true, isInitial: true);
    if (!_disposed && _isTabActive && state.deck.isNotEmpty) {
      unawaited(_playCurrentReel());
    }
  }

  /// Re-tunes the live Reels deck to a new vibe chip or `UnheardTunerSheet` query.
  Future<void> applyQuery(
    UnheardTunerQuery query, {
    required String vibeLabel,
  }) async {
    if (_disposed) return;
    _cancelFlowTimers();
    _fetchToken?.cancel('Query changed');
    await _stopAndCancelDecks();
    _laneIndex = 0;
    _consecutiveAutoScrolls = 0;
    _sessionSeenKeys.clear();
    _boostedSeedArtists.clear();
    _boostedVideoIds.clear();
    _standbyPreparedTrackId = null;
    state = state.copyWith(
      deck: const <DiscoveryTrackCandidate>[],
      currentIndex: 0,
      isInitialLoading: true,
      isAppending: false,
      isUserPaused: false,
      activeQuery: query,
      activeVibeLabel: vibeLabel,
      activePositionMs: 0,
      activeAudioMode: DigReelAudioMode.loading,
    );
    await _appendNextBatch(fastFirstPass: true, isInitial: true);
    if (!_disposed && _isTabActive && state.deck.isNotEmpty) {
      unawaited(_playCurrentReel());
    }
  }

  Future<void> _appendNextBatch({
    bool fastFirstPass = false,
    bool isInitial = false,
  }) async {
    if (_disposed || state.isAppending) return;
    final token = CancelToken();
    _fetchToken = token;
    final querySnapshot = state.activeQuery;
    state = state.copyWith(
      isAppending: true,
      isInitialLoading: isInitial ? true : state.isInitialLoading,
    );
    try {
      final batch = await _service.fetchDigBatch(
        query: querySnapshot,
        sessionSeenKeys: _sessionSeenKeys,
        boostedSeedArtists: List<String>.unmodifiable(_boostedSeedArtists),
        boostedVideoIds: List<String>.unmodifiable(_boostedVideoIds),
        rejectedArtistKeys: Set<String>.unmodifiable(_rejectedArtistKeys),
        laneIndex: _laneIndex++,
        count: 12,
        fastFirstPass: fastFirstPass,
        cancelToken: token,
      );
      if (_disposed ||
          token.isCancelled ||
          querySnapshot.cacheProfileKey != state.activeQuery.cacheProfileKey) {
        return;
      }
      if (batch.isNotEmpty) {
        for (final c in batch) {
          final k = canonicalTrackLookupKey(c.track.title, c.track.artist);
          if (k.isNotEmpty) _sessionSeenKeys.add(k);
        }
        final merged = <DiscoveryTrackCandidate>[...state.deck, ...batch];
        state = state.copyWith(
          deck: List<DiscoveryTrackCandidate>.unmodifiable(merged),
          isInitialLoading: false,
          isAppending: false,
        );
        // Only local palette/cache pre-warm — zero online lyrics calls for N+1/N+2.
        _prewarmLocalPaletteOnly(state.currentIndex);
        if (_isTabActive &&
            !state.isUserPaused &&
            _standbyPreparedTrackId == null &&
            state.currentIndex + 1 < state.deck.length) {
          _schedulePrebufferAfterDwell(_playbackGen);
        }
      } else if (_laneIndex <= 6 && !token.isCancelled) {
        state = state.copyWith(isAppending: false);
        await _appendNextBatch(fastFirstPass: false, isInitial: isInitial);
        return;
      } else {
        state = state.copyWith(isInitialLoading: false, isAppending: false);
      }
    } catch (_) {
      if (!_disposed) {
        state = state.copyWith(isInitialLoading: false, isAppending: false);
      }
    }
  }

  /// Called when vertical `PageView` lands on [newIndex].
  /// Layer 1 settle debounce (`400ms`) prevents skipped swipes from hitting the network.
  Future<void> onPageChanged(int newIndex, {bool isAutoAdvance = false}) async {
    if (_disposed || newIndex < 0 || newIndex >= state.deck.length) return;
    final prevIndex = state.currentIndex;
    final prevCandidate = state.currentCandidate;
    if (!isAutoAdvance) {
      _consecutiveAutoScrolls = 0;
      _recordSwipeForShield();
      if (prevCandidate != null && prevIndex != newIndex) {
        final elapsedMs =
            DateTime.now().millisecondsSinceEpoch - _activeIndexEnteredAtMs;
        if (_activeIndexEnteredAtMs > 0 &&
            elapsedMs < _negativeSwipeThresholdMs) {
          recordNegativeSignal(prevCandidate.track);
        }
      }
    }

    _cancelFlowTimers();
    _activeResolveToken?.cancel('Swiped reel');
    _standbyResolveToken?.cancel('Swiped reel');
    _autoAdvanceEmittedForCurrent = false;

    // Immediately pause previous audio so swiping feels instantaneous.
    try {
      await _activeDeck.pause();
    } catch (_) {}

    state = state.copyWith(
      currentIndex: newIndex,
      activePositionMs: 0,
      isPlaying: false,
      isUserPaused: false,
      isHoldingPause: false,
      activeAudioMode: DigReelAudioMode.loading,
    );

    if (newIndex >= state.deck.length - _lowWaterThreshold) {
      unawaited(_appendNextBatch());
    }
    if (!_isTabActive) return;

    // Fast path: if standby deck is already pre-buffered for this exact reel, swap immediately!
    final target = state.deck[newIndex];
    if (_standbyPreparedTrackId == target.track.id) {
      await _playCurrentReel();
      return;
    }

    // Layer 1: 400ms settle debounce before any network audio/lyrics call.
    final gen = ++_playbackGen;
    _settleDebounceTimer = Timer(
      const Duration(milliseconds: _settleDebounceMs),
      () {
        if (_disposed || !_isTabActive || gen != _playbackGen) return;
        unawaited(_playCurrentReel());
      },
    );
  }

  void _schedulePrebufferAfterDwell(int activeGen) {
    _prebufferDwellTimer?.cancel();
    if (!_isTabActive || state.isUserPaused || _fastBrowseMode) return;
    _prebufferDwellTimer = Timer(
      const Duration(milliseconds: _prebufferDwellMs),
      () {
        if (_disposed ||
            !_isTabActive ||
            state.isUserPaused ||
            activeGen != _playbackGen ||
            _fastBrowseMode) {
          return;
        }
        unawaited(_prebufferNextReel(activeGen));
      },
    );
  }

  Future<void> _playCurrentReel() async {
    final current = state.currentCandidate;
    if (_disposed || !_isTabActive || current == null || state.isUserPaused) {
      return;
    }

    final gen = ++_playbackGen;
    _activeIndexEnteredAtMs = DateTime.now().millisecondsSinceEpoch;
    _positiveRecordedForCurrent = false;
    _autoAdvanceEmittedForCurrent = false;
    _activeResolveToken?.cancel('Swiped reel');
    final resolveToken = CancelToken();
    _activeResolveToken = resolveToken;

    // Fast path: standby deck is ALREADY pre-buffered for this exact reel!
    if (_standbyPreparedTrackId == current.track.id) {
      try {
        await _activeDeck.stop();
      } catch (_) {}
      _activeIsA = !_activeIsA;
      _standbyPreparedTrackId = null;

      _activeStartPosMs = _standbyHookStartMs;
      _activeLoopEndMs = _standbyHookStartMs + _standbyHookDurationMs;
      state = state.copyWith(
        isPlaying: true,
        isHoldingPause: false,
        activePositionMs: _standbyHookStartMs,
        activeHookStartMs: _standbyHookStartMs,
        activeHookDurationMs: _standbyHookDurationMs,
        activeAudioMode: _standbyAudioMode,
      );
      try {
        await _activeDeck.play();
      } catch (_) {}
      if ((state.metaByTrackId[current.track.id]?.lyrics == null) &&
          !_fastBrowseMode) {
        final targetId = current.track.id;
        final modeBefore = _standbyAudioMode;
        unawaited(
          _ensureMetaLoaded(
            current,
            cancelToken: resolveToken,
            allowOnlineLyrics: true,
          ).then((loaded) {
            if (_disposed || resolveToken.isCancelled) return;
            final shouldPromoteSynced =
                modeBefore == DigReelAudioMode.fullStreamHook &&
                (loaded.lyrics?.hasSyncedLyrics ?? false) &&
                (loaded.lyrics?.lines.isNotEmpty ?? false);
            final promotedMode = shouldPromoteSynced
                ? DigReelAudioMode.fullStreamSynced
                : modeBefore;
            _updateMeta(targetId, loaded.copyWith(audioMode: promotedMode));
            if (shouldPromoteSynced &&
                state.currentCandidate?.track.id == targetId) {
              state = state.copyWith(activeAudioMode: promotedMode);
            }
          }),
        );
      }
      _armIdleLoopTimer();
      _prewarmLocalPaletteOnly(state.currentIndex);
      _schedulePrebufferAfterDwell(gen);
      return;
    }

    try {
      await _activeDeck.stop();
    } catch (_) {}
    state = state.copyWith(
      isPlaying: false,
      activeAudioMode: DigReelAudioMode.loading,
      activePositionMs: 0,
    );

    // Layer 2: Fast-Browse Mode plays ONLY inline headerless Deezer previews
    // (0 YT /player, 0 JioSaavn, 0 online lyrics calls).
    final previewUrl = current.deezerPreviewUrl?.trim();
    if (_fastBrowseMode && previewUrl != null && previewUrl.isNotEmpty) {
      try {
        await _activeDeck.setUrl(previewUrl, preload: true);
        await _activeDeck.seek(Duration.zero);
        if (_disposed || gen != _playbackGen || !_isTabActive || state.isUserPaused) {
          return;
        }
        _activeStartPosMs = 0;
        _activeLoopEndMs = _hookLoopDurationMs;
        state = state.copyWith(
          isPlaying: true,
          isHoldingPause: false,
          activePositionMs: 0,
          activeHookStartMs: 0,
          activeHookDurationMs: _hookLoopDurationMs,
          activeAudioMode: DigReelAudioMode.deezerPreview,
        );
        await _activeDeck.play();
        _armIdleLoopTimer();
        unawaited(_ensurePaletteOnly(current));
        return;
      } catch (_) {}
    }

    final metaFuture = _ensureMetaLoaded(
      current,
      cancelToken: resolveToken,
      allowOnlineLyrics: !_fastBrowseMode,
    );
    final fastMeta = await metaFuture
        .then<DigReelMeta?>((m) => m)
        .timeout(
          const Duration(milliseconds: 600),
          onTimeout: () => null,
        );
    if (_disposed || gen != _playbackGen || !_isTabActive || state.isUserPaused) {
      return;
    }

    final prepared = await _prepareDeckForCandidate(
      _activeDeck,
      current,
      meta: fastMeta,
      metaFuture: fastMeta == null ? metaFuture : null,
      cancelToken: resolveToken,
    );
    if (_disposed || gen != _playbackGen || !_isTabActive || state.isUserPaused) {
      return;
    }

    if (prepared.mode == DigReelAudioMode.failed) {
      state = state.copyWith(
        isPlaying: false,
        activeAudioMode: DigReelAudioMode.failed,
      );
      return;
    }

    _activeStartPosMs = prepared.startMs;
    _activeLoopEndMs = prepared.startMs + prepared.hookDurationMs;
    final latestMeta = state.metaByTrackId[current.track.id] ?? fastMeta;
    if (latestMeta != null) {
      _updateMeta(
        current.track.id,
        latestMeta.copyWith(
          audioMode: prepared.mode,
          chorusStartMs: prepared.startMs,
        ),
      );
    } else {
      unawaited(
        metaFuture.then((loaded) {
          if (_disposed) return;
          _updateMeta(
            current.track.id,
            loaded.copyWith(
              audioMode: prepared.mode,
              chorusStartMs: prepared.startMs,
            ),
          );
        }),
      );
    }
    state = state.copyWith(
      isPlaying: true,
      isHoldingPause: false,
      activePositionMs: prepared.startMs,
      activeHookStartMs: prepared.startMs,
      activeHookDurationMs: prepared.hookDurationMs,
      activeAudioMode: prepared.mode,
    );
    try {
      await _activeDeck.play();
    } catch (_) {}
    _armIdleLoopTimer();
    _prewarmLocalPaletteOnly(state.currentIndex);
    _schedulePrebufferAfterDwell(gen);
  }

  Future<void> _prebufferNextReel(int activeGen) async {
    final nextIdx = state.currentIndex + 1;
    if (_disposed || !_isTabActive || nextIdx >= state.deck.length) return;
    final next = state.deck[nextIdx];
    if (_standbyPreparedTrackId == next.track.id) return;

    _standbyResolveToken?.cancel('Prebuffer superseded');
    final token = CancelToken();
    _standbyResolveToken = token;

    try {
      await _standbyDeck.stop();
    } catch (_) {}
    _standbyPreparedTrackId = null;

    // Layer 4: zero online LRCLIB calls for standby N+1.
    final meta = await _ensureMetaLoaded(
      next,
      cancelToken: token,
      allowOnlineLyrics: false,
    );
    if (_disposed || activeGen != _playbackGen || token.isCancelled) return;

    final prepared = await _prepareDeckForCandidate(
      _standbyDeck,
      next,
      meta: meta,
      cancelToken: token,
    );
    if (_disposed || activeGen != _playbackGen || token.isCancelled) return;
    if (prepared.mode == DigReelAudioMode.failed) return;

    _standbyPreparedTrackId = next.track.id;
    _standbyAudioMode = prepared.mode;
    _standbyHookStartMs = prepared.startMs;
    _standbyHookDurationMs = prepared.hookDurationMs;
    _updateMeta(
      next.track.id,
      meta.copyWith(
        audioMode: prepared.mode,
        chorusStartMs: prepared.startMs,
      ),
    );
  }

  Future<({DigReelAudioMode mode, int startMs, int hookDurationMs})>
  _prepareDeckForCandidate(
    AudioPlayer deck,
    DiscoveryTrackCandidate candidate, {
    required DigReelMeta? meta,
    Future<DigReelMeta>? metaFuture,
    required CancelToken cancelToken,
  }) async {
    final track = candidate.track;
    var hasSynced =
        meta?.lyrics != null &&
        meta!.lyrics!.hasSyncedLyrics &&
        meta.lyrics!.lines.isNotEmpty;
    final previewUrl = candidate.deezerPreviewUrl?.trim();

    if (!hasSynced && previewUrl != null && previewUrl.isNotEmpty) {
      try {
        await deck.setUrl(previewUrl, preload: true);
        await deck.seek(Duration.zero);
        return (
          mode: DigReelAudioMode.deezerPreview,
          startMs: 0,
          hookDurationMs: _hookLoopDurationMs,
        );
      } catch (_) {}
    }

    try {
      ResolvedStream? resolved;
      DigReelMeta? resolvedMeta = meta;
      final resolveFuture = _streamResolver
          .resolve(track, cancelToken: cancelToken)
          .timeout(const Duration(milliseconds: 4000));
      if (metaFuture != null) {
        await Future.wait([
          resolveFuture.then((v) => resolved = v).catchError((_) => null),
          metaFuture
              .then((m) => resolvedMeta = m)
              .catchError((_) => const DigReelMeta()),
        ]);
      } else {
        resolved = await resolveFuture;
      }
      if (resolved != null && !cancelToken.isCancelled) {
        hasSynced =
            resolvedMeta?.lyrics != null &&
            resolvedMeta!.lyrics!.hasSyncedLyrics &&
            resolvedMeta!.lyrics!.lines.isNotEmpty;
        final targetStartMs = hasSynced
            ? ((resolvedMeta?.chorusStartMs ?? 0) > 0
                  ? resolvedMeta!.chorusStartMs
                  : (DigChorusDetector.detectChorusStartMs(
                          resolvedMeta?.lyrics,
                          trackDurationMs: track.durationMs,
                        ) ??
                        0))
            : (track.durationMs > 60000
                  ? (track.durationMs * 0.32).round()
                  : 0);
        if (resolved!.isLocal) {
          await deck.setFilePath(
            resolved!.uri,
            initialPosition: Duration(milliseconds: targetStartMs),
            preload: true,
          );
        } else {
          await deck.setAudioSource(
            AudioSource.uri(
              Uri.parse(resolved!.uri),
              headers: resolved!.headers.isEmpty ? null : resolved!.headers,
            ),
            initialPosition: Duration(milliseconds: targetStartMs),
            preload: true,
          );
        }
        return (
          mode: hasSynced
              ? DigReelAudioMode.fullStreamSynced
              : DigReelAudioMode.fullStreamHook,
          startMs: targetStartMs,
          hookDurationMs: _hookLoopDurationMs,
        );
      }
    } catch (_) {}

    if (previewUrl != null && previewUrl.isNotEmpty) {
      try {
        await deck.setUrl(previewUrl, preload: true);
        await deck.seek(Duration.zero);
        return (
          mode: DigReelAudioMode.deezerPreview,
          startMs: 0,
          hookDurationMs: _hookLoopDurationMs,
        );
      } catch (_) {}
    }

    return (
      mode: DigReelAudioMode.failed,
      startMs: 0,
      hookDurationMs: _hookLoopDurationMs,
    );
  }

  /// Layer 4: pre-warms ONLY palettes for `N+1` / `N+2` (zero online lyrics calls).
  void _prewarmLocalPaletteOnly(int centerIndex) {
    for (final offset in const [1, 2]) {
      final idx = centerIndex + offset;
      if (idx >= 0 && idx < state.deck.length) {
        unawaited(_ensurePaletteOnly(state.deck[idx]));
      }
    }
  }

  Future<void> _ensurePaletteOnly(DiscoveryTrackCandidate candidate) async {
    final track = candidate.track;
    final existing = state.metaByTrackId[track.id];
    if (existing?.palette != null) return;
    try {
      final palette = await PaletteExtractor.extractForTrack(
        trackId: track.id,
        artworkUrl: track.artworkUrl,
      );
      if (_disposed) return;
      _updateMeta(
        track.id,
        (existing ?? const DigReelMeta()).copyWith(palette: palette),
      );
    } catch (_) {}
  }

  Future<DigReelMeta> _ensureMetaLoaded(
    DiscoveryTrackCandidate candidate, {
    CancelToken? cancelToken,
    bool allowOnlineLyrics = true,
  }) async {
    final track = candidate.track;
    final existing = state.metaByTrackId[track.id];
    if (existing != null &&
        (existing.lyrics != null || !allowOnlineLyrics) &&
        existing.palette != null) {
      return existing;
    }

    LyricsDocument? lyrics = existing?.lyrics;
    ExtractedPalette? palette = existing?.palette;
    await Future.wait([
      if (lyrics == null && allowOnlineLyrics)
        () async {
          try {
            lyrics = await _lrclibService
                .getLyrics(track, cancelToken: cancelToken)
                .timeout(const Duration(milliseconds: 2000));
          } catch (_) {}
        }(),
      if (palette == null)
        () async {
          try {
            palette = await PaletteExtractor.extractForTrack(
              trackId: track.id,
              artworkUrl: track.artworkUrl,
            );
          } catch (_) {}
        }(),
    ]);

    final chorusStart =
        DigChorusDetector.detectChorusStartMs(
          lyrics,
          trackDurationMs: track.durationMs,
        ) ??
        0;
    final excerpt = DigChorusDetector.extractPlainChorusExcerpt(lyrics);
    final meta = DigReelMeta(
      lyrics: lyrics,
      palette: palette,
      chorusStartMs: chorusStart,
      plainExcerpt: excerpt,
      audioMode: existing?.audioMode ?? DigReelAudioMode.loading,
    );
    _updateMeta(track.id, meta);
    return meta;
  }

  void _updateMeta(String trackId, DigReelMeta meta) {
    if (_disposed) return;
    final next = Map<String, DigReelMeta>.from(state.metaByTrackId);
    next[trackId] = meta;
    state = state.copyWith(
      metaByTrackId: Map<String, DigReelMeta>.unmodifiable(next),
    );
  }

  /// Instant `0ms` single-tap pause/resume toggle. Returns the new `isPlaying`
  /// state so the UI can trigger an isolated play/pause icon pulse.
  bool toggleUserPause() {
    if (_disposed) return false;
    _consecutiveAutoScrolls = 0;
    final nextPaused = !state.isUserPaused;
    if (nextPaused) {
      _idleLoopTimer?.cancel();
      _prebufferDwellTimer?.cancel();
      state = state.copyWith(isUserPaused: true, isPlaying: false);
      unawaited(_activeDeck.pause());
      return false;
    } else {
      state = state.copyWith(isUserPaused: false, isPlaying: true);
      if ((state.activeAudioMode == DigReelAudioMode.loading ||
              state.activeAudioMode == DigReelAudioMode.failed) &&
          (_activeResolveToken == null || _activeResolveToken!.isCancelled)) {
        unawaited(_playCurrentReel());
      } else {
        unawaited(_activeDeck.play());
        _armIdleLoopTimer();
        _schedulePrebufferAfterDwell(_playbackGen);
      }
      return true;
    }
  }

  void toggleLyrics() {
    if (_disposed) return;
    state = state.copyWith(lyricsEnabled: !state.lyricsEnabled);
  }

  void recordPositiveSignal(Track track) {
    final cleanArtist = track.artist.trim();
    final aKey = canonicalArtistKey(cleanArtist);
    if (cleanArtist.isNotEmpty && aKey.isNotEmpty) {
      _rejectedArtistKeys.remove(aKey);
      _boostedSeedArtists.removeWhere((e) => canonicalArtistKey(e) == aKey);
      _boostedSeedArtists.insert(0, cleanArtist);
      if (_boostedSeedArtists.length > 6) {
        _boostedSeedArtists.removeLast();
      }
    }
    if (track.source == 'youtube' && track.sourceId.trim().isNotEmpty) {
      final vid = track.sourceId.trim();
      _boostedVideoIds.remove(vid);
      _boostedVideoIds.insert(0, vid);
      if (_boostedVideoIds.length > 4) {
        _boostedVideoIds.removeLast();
      }
    }
  }

  void recordNegativeSignal(Track track) {
    final aKey = canonicalArtistKey(track.artist);
    if (aKey.isEmpty) return;
    _rejectedArtistKeys.add(aKey);
    _boostedSeedArtists.removeWhere((e) => canonicalArtistKey(e) == aKey);
  }

  Future<void> dismissAndRemoveCurrent(String reason) async {
    final current = state.currentCandidate;
    if (_disposed || current == null) return;
    _consecutiveAutoScrolls = 0;
    recordNegativeSignal(current.track);
    unawaited(_discoveryDao.dismissTrack(current.track, reason: reason));

    final nextDeck = List<DiscoveryTrackCandidate>.from(state.deck)
      ..removeAt(state.currentIndex);
    final nextIdx = nextDeck.isEmpty
        ? 0
        : state.currentIndex.clamp(0, nextDeck.length - 1);
    state = state.copyWith(
      deck: List<DiscoveryTrackCandidate>.unmodifiable(nextDeck),
      currentIndex: nextIdx,
      activePositionMs: 0,
      isUserPaused: false,
    );
    if (nextDeck.length <= _lowWaterThreshold) {
      unawaited(_appendNextBatch());
    }
    if (_isTabActive && nextDeck.isNotEmpty) {
      await _playCurrentReel();
    } else {
      await pauseAndStopAll();
    }
  }

  Future<void> playFullTrack(DiscoveryTrackCandidate candidate) async {
    recordPositiveSignal(candidate.track);
    await pauseAndStopAll();
    final handler = _mainHandler;
    if (handler != null) {
      await handler.playTrackFromSource(
        candidate.track,
        playSource: 'dig_reels',
      );
    }
  }

  Future<void> pauseAndStopAll() async {
    _cancelFlowTimers();
    _playbackGen++;
    await _stopAndCancelDecks();
    if (!_disposed) {
      state = state.copyWith(isPlaying: false, isHoldingPause: false);
    }
  }

  Future<void> _stopAndCancelDecks() async {
    _activeResolveToken?.cancel('Stopped');
    _standbyResolveToken?.cancel('Stopped');
    _standbyPreparedTrackId = null;
    try {
      await _deckA.pause();
      await _deckA.stop();
    } catch (_) {}
    try {
      await _deckB.pause();
      await _deckB.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _isTabActive = false;
    _cancelFlowTimers();
    _fetchToken?.cancel('Disposed');
    _activeResolveToken?.cancel('Disposed');
    _standbyResolveToken?.cancel('Disposed');
    unawaited(_posSubA?.cancel());
    unawaited(_posSubB?.cancel());
    unawaited(_stateSubA?.cancel());
    unawaited(_stateSubB?.cancel());
    unawaited(_deckA.dispose());
    unawaited(_deckB.dispose());
    super.dispose();
  }
}

final digFeedControllerProvider =
    StateNotifierProvider<DigFeedController, DigFeedState>((ref) {
      MeloAudioHandler? handler;
      try {
        handler = ref.read(audioHandlerProvider);
      } catch (_) {}
      return DigFeedController(
        service: ref.watch(discoveryParadiseServiceProvider),
        discoveryDao: ref.watch(discoveryDaoProvider),
        settingsDao: ref.watch(settingsDaoProvider),
        streamResolver: ref.watch(streamResolverProvider),
        lrclibService: ref.watch(lrclibServiceProvider),
        mainHandler: handler,
      );
    });
