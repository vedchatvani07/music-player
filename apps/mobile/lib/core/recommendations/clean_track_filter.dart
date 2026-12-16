import '../../data/models/track.dart';
import '../services/artwork_upgrade_service.dart';
import '../utils/track_normalization.dart';

/// Pure Clean-Originals filter applied strictly to Radio mixes, Quick Picks,
/// and Home Recommendations (never blocks explicit Search queries).
abstract final class CleanTrackFilter {
  static const int minDurationMs = 90 * 1000;
  static const int maxDurationMs = 540 * 1000;

  static const List<String> junkKeywords = <String>[
    'remix',
    'mashup',
    'megamix',
    'mash-up',
    'slowed',
    'reverb',
    '8d',
    '16d',
    'lofi',
    'lo-fi',
    'lofi flip',
    'lo-fi version',
    'trap mix',
    'club mix',
    'bootleg',
    'tiktok version',
    'reels version',
    'dj ',
    'dj mix',
    'jukebox',
    'nonstop',
    'non-stop',
    'non stop',
    'medley',
    'karaoke',
    'ringtone',
    'whatsapp status',
    'status video',
    'cover',
    'instrumental cover',
    'cover by',
    'tribute',
    'sped up',
    'nightcore',
    'bass boosted',
    'full album',
    'full song',
    'full video',
    'video song',
    'audio song',
    'official video',
    'best of',
    'best ever',
    'top 10',
    'top 20',
    'party mix',
    'audio jukebox',
    'fan made',
    'fan video',
    'amv',
    'edit audio',
    'shorts',
    '1 hour',
    'looped',
    'lyrical',
    'lyrical video',
    'performing',
    'live at',
    'live performance',
    'unplugged',
    'concert',
    'interview',
    'making of',
    'behind the scenes',
    'dialogue',
    'teaser',
    'trailer',
    'promo',
    'reaction',
  ];

  static const List<String> _aggregatorChannelTokens = <String>[
    'latest songs',
    'new hindi songs',
    'hindi songs',
    'punjabi songs',
    'bollywood songs',
    'music hub',
    'status',
    'lyrics',
    'lyrical',
    't-series apna punjab',
    'jukebox',
    'dj ',
    'whatsapp',
    'trending',
    'viral',
    'official video',
    'full video',
    'fan club',
    'fan page',
    'fanmade',
  ];

  static final RegExp _trailingYearRegex = RegExp(r'\b202[0-7]\b');
  static final RegExp _whitespaceRegex = RegExp(r'\s');
  static final RegExp _anyJunkLiteralRegex = RegExp(
    junkKeywords.map((kw) => RegExp.escape(kw.trim())).join('|'),
  );
  static final Map<String, RegExp> _wordPatternCache = <String, RegExp>{};

  static RegExp _wordPatternFor(String kw, {required bool prefix}) {
    return _wordPatternCache.putIfAbsent(kw, () {
      final escaped = RegExp.escape(kw.trim());
      return prefix
          ? RegExp('(?:^|\\b)$escaped\\b', caseSensitive: false)
          : RegExp('\\b$escaped\\b', caseSensitive: false);
    });
  }

  static final List<({String token, String literal, bool prefix})>
      _preparedAggregatorTokens = _aggregatorChannelTokens
          .map(
            (token) => (
              token: token,
              literal: token.trim(),
              prefix: token.endsWith(' '),
            ),
          )
          .toList(growable: false);

  /// Linear-time O(N) check for numeric uploader suffixes (e.g. `Prit Patel 3`)
  /// without backtracking `^.+\\s+\\d{1,2}$` regex overhead.
  static bool _hasNumericUploaderSuffix(String trimmed) {
    final lastSpace = trimmed.lastIndexOf(_whitespaceRegex);
    if (lastSpace <= 0 || lastSpace >= trimmed.length - 1) return false;
    final tail = trimmed.substring(lastSpace + 1);
    if (tail.isEmpty || tail.length > 2) return false;
    for (var i = 0; i < tail.length; i++) {
      final code = tail.codeUnitAt(i);
      if (code < 0x30 || code > 0x39) return false;
    }
    return true;
  }

  static final List<({String token, String literal, bool prefix})>
      _preparedKeywords = junkKeywords
          .map(
            (kw) => (
              token: kw,
              literal: kw.trim(),
              prefix: kw.endsWith(' '),
            ),
          )
          .toList(growable: false);

  /// Returns `true` when [artist] looks like a fan channel, status uploader,
  /// aggregator channel, or numbered re-uploader (e.g. `Prit Patel 3`).
  static bool isAggregatorOrFanChannel(
    String artist, {
    bool hasVerifiedSquareCover = false,
  }) {
    final trimmed = artist.trim();
    if (trimmed.isEmpty) return true;
    final lower = trimmed.toLowerCase();
    for (final entry in _preparedAggregatorTokens) {
      if (!lower.contains(entry.literal)) continue;
      if (entry.prefix) {
        if (lower.startsWith(entry.token) ||
            lower.contains(' ${entry.token}')) {
          return true;
        }
      } else if (_wordPatternFor(entry.token, prefix: false).hasMatch(lower)) {
        return true;
      }
    }
    if (_trailingYearRegex.hasMatch(lower)) return true;
    if (!hasVerifiedSquareCover && _hasNumericUploaderSuffix(trimmed)) {
      return true;
    }
    return false;
  }

  /// Extracts any modifier tokens explicitly present in [seedTrack] so
  /// intentional vibe mixes (e.g. from a lofi or remix seed) permit that vibe.
  static Set<String> extractSeedAllowedModifiers(Track? seedTrack) {
    if (seedTrack == null) return const <String>{};
    final haystack = '${seedTrack.title} ${seedTrack.artist}'.toLowerCase();
    final allowed = <String>{};
    for (final entry in _preparedKeywords) {
      if (haystack.contains(entry.literal) &&
          _wordPatternFor(entry.token, prefix: entry.prefix)
              .hasMatch(haystack)) {
        allowed.add(entry.token);
      }
    }
    return allowed;
  }

  /// Returns whether [track] passes Clean Originals keyword filtering,
  /// fan/aggregator channel blocking, and the 75s–540s duration sanity guard.
  static bool isCleanOriginal(
    Track track, {
    Track? seedTrack,
    Set<String>? allowedModifiers,
    bool rejectVideoFrames = false,
    bool allowAcousticUnplugged = false,
  }) {
    if (track.title.trim().isEmpty || track.artist.trim().isEmpty) {
      return false;
    }

    if (track.durationMs > 0 &&
        (track.durationMs < minDurationMs || track.durationMs > maxDurationMs)) {
      return false;
    }

    final isVideoFrame = ArtworkUpgradeService.isVideoFrameThumbnail(
      track.artworkUrl,
    );
    if (rejectVideoFrames && isVideoFrame) {
      return false;
    }

    final hasVerifiedSquareCover =
        ArtworkUpgradeService.isValidRealArtworkUrl(track.artworkUrl) &&
        !isVideoFrame;
    if (isAggregatorOrFanChannel(
      track.artist,
      hasVerifiedSquareCover: hasVerifiedSquareCover,
    )) {
      return false;
    }

    final exceptions = <String>{
      ...(allowedModifiers ?? extractSeedAllowedModifiers(seedTrack)),
      if (allowAcousticUnplugged) ...const ['unplugged', 'lofi', 'lo-fi'],
    };
    final haystack = '${track.title} ${track.artist} ${track.album ?? ''}'
        .toLowerCase();
    if (!_anyJunkLiteralRegex.hasMatch(haystack)) {
      return true;
    }
    for (final entry in _preparedKeywords) {
      if (exceptions.contains(entry.token)) continue;
      if (haystack.contains(entry.literal) &&
          _wordPatternFor(entry.token, prefix: entry.prefix)
              .hasMatch(haystack)) {
        return false;
      }
    }
    return true;
  }

  /// Stricter check enforcing both [isCleanOriginal] and zero 16:9 video-frame
  /// artwork URLs.
  static bool isStudioCandidate(
    Track track, {
    Track? seedTrack,
    Set<String>? allowedModifiers,
  }) {
    return isCleanOriginal(
      track,
      seedTrack: seedTrack,
      allowedModifiers: allowedModifiers,
      rejectVideoFrames: true,
    );
  }

  static const List<String> _verifiedOfficialLabels = <String>[
    '- topic',
    't-series',
    'speed records',
    'desi melodies',
    'sony music india',
    'zee music',
    'saregama',
    'yrf',
    'tips',
    'vevo',
  ];

  /// Higher score prefers official studio/square-cover tracks and verified
  /// labels/Topic channels over generic uploads.
  static double officialAudioScore(Track track) {
    var score = 0.0;
    final art = (track.artworkUrl ?? '').toLowerCase();
    final artistLower = track.artist.toLowerCase();
    final titleLower = track.title.toLowerCase();

    if (track.source == 'jiosaavn') {
      score += 1.2;
    }
    if (_verifiedOfficialLabels.any(artistLower.contains)) {
      score += 1.0;
    }
    if (art.contains('googleusercontent.com') &&
        (art.contains('w544-h544') ||
            art.contains('w1000-h1000') ||
            art.contains('s544'))) {
      score += 1.5;
    } else if (art.contains('mzstatic.com') ||
        art.contains('saavncdn.com') ||
        art.contains('dzcdn.net')) {
      score += 1.5;
    } else if (ArtworkUpgradeService.isVideoFrameThumbnail(art)) {
      score -= 1.0;
    }
    if (!titleLower.contains('lyric') && !titleLower.contains('video')) {
      score += 0.5;
    }
    return score;
  }

  /// Filters candidates through [isCleanOriginal], prefers official studio audio
  /// when duplicates exist, and deduplicates matching `(cleanTitle, primaryArtist)` pairs.
  static List<Track> filterAndDeduplicate(
    Iterable<Track> candidates, {
    Track? seedTrack,
    Set<String> excludeNormalizedKeys = const <String>{},
    Set<String> excludeTrackIds = const <String>{},
    bool rejectVideoFrames = false,
    bool allowAcousticUnplugged = false,
  }) {
    final allowed = extractSeedAllowedModifiers(seedTrack);
    final seedKey = seedTrack != null ? normalizedTrackKey(seedTrack) : null;
    final seenIds = <String>{...excludeTrackIds};
    final seenKeys = <String>{...excludeNormalizedKeys};
    if (seedKey != null && seedKey.isNotEmpty) {
      seenKeys.add(seedKey);
    }

    final clean = <Track>[];
    final aggCache = <String, bool>{};
    for (final t in candidates) {
      if (t.title.trim().isEmpty || t.artist.trim().isEmpty) continue;
      if (t.durationMs > 0 &&
          (t.durationMs < minDurationMs || t.durationMs > maxDurationMs)) {
        continue;
      }
      final isVideoFrame = ArtworkUpgradeService.isVideoFrameThumbnail(
        t.artworkUrl,
      );
      if (rejectVideoFrames && isVideoFrame) continue;
      final hasVerifiedSquareCover =
          ArtworkUpgradeService.isValidRealArtworkUrl(t.artworkUrl) &&
          !isVideoFrame;
      final cacheKey = '${t.artist}::$hasVerifiedSquareCover';
      final isAgg = aggCache.putIfAbsent(
        cacheKey,
        () => isAggregatorOrFanChannel(
          t.artist,
          hasVerifiedSquareCover: hasVerifiedSquareCover,
        ),
      );
      if (isAgg) continue;

      final haystack = '${t.title} ${t.artist} ${t.album ?? ''}'.toLowerCase();
      var junk = false;
      if (_anyJunkLiteralRegex.hasMatch(haystack)) {
        final exceptions = allowAcousticUnplugged
            ? <String>{...allowed, ...const ['unplugged', 'lofi', 'lo-fi']}
            : allowed;
        for (final entry in _preparedKeywords) {
          if (exceptions.contains(entry.token)) continue;
          if (haystack.contains(entry.literal) &&
              _wordPatternFor(entry.token, prefix: entry.prefix)
                  .hasMatch(haystack)) {
            junk = true;
            break;
          }
        }
      }
      if (!junk) clean.add(t);
    }

    // Group duplicates by normalized (cleanTitle, primaryArtist) and keep highest-quality studio copy.
    final bestByKey = <String, Track>{};
    final order = <String>[];
    final normArtistCache = <String, String>{};
    for (final track in clean) {
      if (seenIds.contains(track.id)) continue;
      final normTitle = normalizeRecommendationTitle(track.title);
      final normArtist = normArtistCache.putIfAbsent(
        track.artist,
        () => normalizePrimaryArtist(track.artist),
      );
      final key = '$normTitle::$normArtist';
      if (key.isEmpty || seenKeys.contains(key)) continue;

      final existing = bestByKey[key];
      if (existing == null) {
        bestByKey[key] = track;
        order.add(key);
      } else if (officialAudioScore(track) > officialAudioScore(existing)) {
        bestByKey[key] = track;
      }
    }

    return [for (final key in order) bestByKey[key]!];
  }
}
