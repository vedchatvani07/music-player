import '../../data/models/track.dart';
import '../utils/track_normalization.dart';
import 'radio_cohort.dart';

enum TempoShift { neutral, slower, faster }

/// Structured directive parsed on-device from a user's natural-language
/// Vibe Steering prompt inside Queue / Radio.
class VibeSteeringDirective {
  const VibeSteeringDirective({
    required this.rawPrompt,
    this.targetCohort,
    this.targetMood,
    this.eraHint,
    this.tempoShift = TempoShift.neutral,
    this.isAcousticUnplugged = false,
    this.isLateNight = false,
    this.keywords = const <String>[],
    this.artistHints = const <String>[],
  });

  final String rawPrompt;

  /// Non-null when the user named a language/cultural cohort (`"Punjabi"`,
  /// `"Bollywood"`, `"English"`, `"K-Pop"`, `"Latin"`, etc.); `null` keeps the
  /// current Radio seed's cohort.
  final RadioCohort? targetCohort;

  /// Target mood bucket (`partyHype`, `sadEmotional`, `chillPleasant`,
  /// `romantic`, `aggressivePhonk`).
  final RadioMoodBucket? targetMood;

  /// Era filter such as `'90s'`, `'2000s'`, `'2010s'`, `'2020s'`, `'classic'`,
  /// or `'latest'`.
  final String? eraHint;

  final TempoShift tempoShift;
  final bool isAcousticUnplugged;
  final bool isLateNight;
  final List<String> keywords;
  final List<String> artistHints;

  bool get keepCurrentCohort => targetCohort == null;

  bool get isEmpty =>
      targetCohort == null &&
      targetMood == null &&
      eraHint == null &&
      tempoShift == TempoShift.neutral &&
      !isAcousticUnplugged &&
      !isLateNight &&
      keywords.isEmpty &&
      artistHints.isEmpty;

  /// Canonical sub-mood token for programmatic inspection & query shaping.
  String? get subMoodTag {
    if (isAcousticUnplugged) return 'acoustic_unplugged';
    if (isLateNight) return 'late_night';
    return targetMood?.id;
  }

  /// Consumer-friendly pill summary (e.g. `Punjabi · Slower · Acoustic`).
  String formatSummaryPill({RadioCohort? activeCohort}) {
    final parts = <String>[];
    final effectiveCohort = targetCohort ?? activeCohort;
    if (effectiveCohort != null && (targetCohort != null || parts.isEmpty)) {
      parts.add(_cohortDisplayLabel(effectiveCohort));
    }
    if (eraHint != null && eraHint!.isNotEmpty) {
      parts.add(
        eraHint == 'classic'
            ? 'Classics'
            : eraHint == 'latest'
            ? 'Latest'
            : eraHint!,
      );
    }
    if (tempoShift == TempoShift.slower) {
      parts.add('Slower');
    } else if (tempoShift == TempoShift.faster) {
      parts.add('Upbeat');
    }
    if (isAcousticUnplugged) {
      parts.add('Acoustic');
    } else if (isLateNight) {
      parts.add('Late Night');
    } else if (targetMood != null) {
      parts.add(_moodDisplayLabel(targetMood!));
    }
    if (parts.isEmpty) return rawPrompt.trim();
    return parts.join(' · ');
  }

  RadioCohort resolveEffectiveCohort(RadioCohort seedCohort) =>
      targetCohort ?? seedCohort;

  RadioMoodBucket resolveEffectiveMood(RadioMoodBucket seedMood) {
    if (targetMood != null) return targetMood!;
    if (isAcousticUnplugged || isLateNight || tempoShift == TempoShift.slower) {
      return RadioMoodBucket.chillPleasant;
    }
    if (tempoShift == TempoShift.faster) {
      return RadioMoodBucket.partyHype;
    }
    return seedMood;
  }

  /// Scores how strongly [candidate] matches this directive (`-1.0 .. +2.0`).
  double scoreCandidate(
    Track candidate, {
    required RadioCohort effectiveCohort,
    List<Track> contextPool = const [],
  }) {
    final candCohort = RadioCohortClassifier.classify(
      candidate,
      radioNeighbors: contextPool,
    );
    if (!RadioCohortClassifier.isHardAllowedCohort(effectiveCohort, candCohort)) {
      return -2.0;
    }

    var score = candCohort == effectiveCohort ? 0.6 : 0.25;
    final haystack =
        '${candidate.title} ${candidate.artist} ${candidate.album ?? ''}'
            .toLowerCase();

    final effectiveMood = resolveEffectiveMood(RadioMoodBucket.chillPleasant);
    if (targetMood != null ||
        isAcousticUnplugged ||
        isLateNight ||
        tempoShift != TempoShift.neutral) {
      final candMood = RadioCohortClassifier.classifyMood(
        candidate,
        radioNeighbors: contextPool,
      );
      final mScore = RadioCohortClassifier.moodMatchScore(effectiveMood, candMood);
      score += mScore > 0 ? mScore * 0.7 : -0.65;
    }

    if (isAcousticUnplugged &&
        (haystack.contains('acoustic') ||
            haystack.contains('unplugged') ||
            haystack.contains('stripped') ||
            haystack.contains('piano'))) {
      score += 0.75;
    }

    if (isLateNight &&
        (haystack.contains('night') ||
            haystack.contains('midnight') ||
            haystack.contains('drive') ||
            haystack.contains('chill') ||
            haystack.contains('slow'))) {
      score += 0.55;
    }

    if (tempoShift == TempoShift.slower && candidate.durationMs >= 225000) {
      score += 0.25;
    } else if (tempoShift == TempoShift.faster &&
        candidate.durationMs > 0 &&
        candidate.durationMs <= 215000) {
      score += 0.25;
    }

    for (final kw in keywords) {
      if (haystack.contains(kw.toLowerCase())) {
        score += 0.35;
      }
    }
    for (final artistHint in artistHints) {
      if (candidate.artist.toLowerCase().contains(artistHint.toLowerCase())) {
        score += 0.85;
      }
    }
    return score;
  }

  /// Generates 2–3 targeted YT Music / JioSaavn search queries aligned with
  /// [seedTrack], [effectiveCohort], and this directive.
  List<String> buildSearchQueries(
    Track seedTrack, {
    required RadioCohort effectiveCohort,
  }) {
    final cohortWord = _cohortQueryWord(effectiveCohort, seedTrack.language);
    final descriptorTokens = <String>[
      if (eraHint != null && eraHint!.isNotEmpty) eraHint!,
      if (isAcousticUnplugged) 'acoustic unplugged',
      if (isLateNight) 'late night chill',
      if (tempoShift == TempoShift.slower && !isAcousticUnplugged) 'slow chill',
      if (tempoShift == TempoShift.faster) 'upbeat party',
      ...keywords.where(
        (k) =>
            k != 'acoustic' &&
            k != 'unplugged' &&
            k != 'late night' &&
            k != 'chill',
      ),
    ];

    if (descriptorTokens.isEmpty && targetMood != null) {
      descriptorTokens.add(_moodQueryWord(targetMood!));
    }

    final descriptor = descriptorTokens.take(3).join(' ').trim();
    final seedArtist = extractPrimaryArtist(seedTrack.artist);
    final keepSameArtistFamily =
        targetCohort == null ||
        targetCohort == RadioCohortClassifier.classify(seedTrack);

    final queries = <String>[
      for (final ah in artistHints.take(2))
        '$ah ${descriptor.isNotEmpty ? descriptor : cohortWord}'.trim(),
      if (keepSameArtistFamily && seedArtist.isNotEmpty)
        '$seedArtist ${descriptor.isNotEmpty ? descriptor : cohortWord} songs'
            .trim(),
      '$cohortWord ${descriptor.isNotEmpty ? descriptor : "hits"} songs'.trim(),
      if (descriptor.isNotEmpty) '$cohortWord $descriptor mix'.trim(),
    ];

    final deduped = <String>[];
    final seen = <String>{};
    for (final q in queries) {
      final clean = q.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
        deduped.add(clean);
      }
    }
    return deduped.take(3).toList(growable: false);
  }

  static String _cohortDisplayLabel(RadioCohort cohort) => switch (cohort) {
    RadioCohort.punjabi => 'Punjabi',
    RadioCohort.hindiBollywood => 'Bollywood',
    RadioCohort.regionalIndian => 'Regional',
    RadioCohort.englishWestern => 'English',
    RadioCohort.kpop => 'K-Pop',
    RadioCohort.latin => 'Latin',
    RadioCohort.instrumental => 'Instrumental',
  };

  static String _cohortQueryWord(RadioCohort cohort, String? rawLanguage) =>
      switch (cohort) {
        RadioCohort.punjabi => 'punjabi',
        RadioCohort.hindiBollywood => 'hindi bollywood',
        RadioCohort.regionalIndian =>
          (rawLanguage != null && rawLanguage.trim().isNotEmpty)
              ? rawLanguage.trim()
              : 'indian',
        RadioCohort.englishWestern => 'english pop r&b',
        RadioCohort.kpop => 'kpop',
        RadioCohort.latin => 'latin urbano',
        RadioCohort.instrumental => 'instrumental ambient',
      };

  static String _moodDisplayLabel(RadioMoodBucket mood) => switch (mood) {
    RadioMoodBucket.partyHype => 'Party',
    RadioMoodBucket.sadEmotional => 'Sad',
    RadioMoodBucket.chillPleasant => 'Chill',
    RadioMoodBucket.romantic => 'Romantic',
    RadioMoodBucket.aggressivePhonk => 'Phonk / Gym',
  };

  static String _moodQueryWord(RadioMoodBucket mood) => switch (mood) {
    RadioMoodBucket.partyHype => 'party dance hits',
    RadioMoodBucket.sadEmotional => 'sad heartbreak songs',
    RadioMoodBucket.chillPleasant => 'chill vibe',
    RadioMoodBucket.romantic => 'romantic love songs',
    RadioMoodBucket.aggressivePhonk => 'gym hype workout',
  };
}

/// Fast on-device natural-language parser for Queue / Radio Vibe Steering.
abstract final class VibeSteerer {
  static const List<String> quickSuggestions = <String>[
    'Slower & acoustic',
    'More upbeat party',
    '2010s classics',
    'Late night chill',
  ];

  static final RegExp _artistHintRegex = RegExp(
    r'\b(?:like|similar to|artists? like|by|more)\s+([a-zA-Z0-9][a-zA-Z0-9\s&\.\-]{1,28}?)(?=\s+(?:but|and|with|vibe|style|songs?|music|only|in|from|more|less|$)|$)',
    caseSensitive: false,
  );

  static const List<String> _genreKeywords = <String>[
    'r&b',
    'hip hop',
    'hip-hop',
    'rap',
    'pop',
    'rock',
    'indie',
    'sufi',
    'ghazal',
    'qawwali',
    'jazz',
    'soul',
    'electronic',
    'synth',
    'house',
    'folk',
    'country',
    'metal',
    'drill',
    'trap',
    'gym',
    'workout',
    'drive',
    'rain',
    'lofi',
    'lo-fi',
    'acoustic',
    'unplugged',
    'piano',
  ];

  static const Set<String> _knownArtists = <String>{
    'karan aujla',
    'diljit dosanjh',
    'ap dhillon',
    'shubh',
    'sidhu moose wala',
    'arijit singh',
    'pritam',
    'atiff aslam',
    'atif aslam',
    'anuv jain',
    'the weeknd',
    'drake',
    'eminem',
    'kendrick lamar',
    'frank ocean',
    'sza',
    'coldplay',
    'taylor swift',
    'badshah',
    'shreya ghoshal',
    'kk',
    'sonu nigam',
    'talwiinder',
  };

  /// Parses [prompt] deterministically in < 1ms without network calls.
  static VibeSteeringDirective parse(String prompt) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) {
      return const VibeSteeringDirective(rawPrompt: '');
    }
    final lower = trimmed.toLowerCase();

    // 1. Cohort / language switch detection
    RadioCohort? targetCohort;
    if (RegExp(r'\b(punjabi|bhangra|pollywood)\b').hasMatch(lower)) {
      targetCohort = RadioCohort.punjabi;
    } else if (RegExp(r'\b(hindi|bollywood|desi|hindustani|indian)\b')
        .hasMatch(lower)) {
      targetCohort = RadioCohort.hindiBollywood;
    } else if (RegExp(r'\b(tamil|telugu|kollywood|tollywood|malayalam|kannada|marathi|gujarati|bengali)\b')
        .hasMatch(lower)) {
      targetCohort = RadioCohort.regionalIndian;
    } else if (RegExp(r'\b(english|western|american|british|us|uk)\b')
        .hasMatch(lower)) {
      targetCohort = RadioCohort.englishWestern;
    } else if (RegExp(r'\b(k[\s-]?pop|korean|j[\s-]?pop|anime|japanese)\b')
        .hasMatch(lower)) {
      targetCohort = RadioCohort.kpop;
    } else if (RegExp(r'\b(latin|spanish|reggaeton|salsa|urbano)\b')
        .hasMatch(lower)) {
      targetCohort = RadioCohort.latin;
    } else if (RegExp(r'\b(instrumental|orchestral|classical|piano\s+only|ambient)\b')
        .hasMatch(lower)) {
      targetCohort = RadioCohort.instrumental;
    }

    // 2. Era detection
    String? eraHint;
    if (RegExp(r'\b(?:19)?80s\b').hasMatch(lower)) {
      eraHint = '80s';
    } else if (RegExp(r'\b(?:19)?90s\b').hasMatch(lower)) {
      eraHint = '90s';
    } else if (RegExp(r'\b(?:2000s|00s|early\s+2000s)\b').hasMatch(lower)) {
      eraHint = '2000s';
    } else if (RegExp(r'\b(?:2010s|10s)\b').hasMatch(lower)) {
      eraHint = '2010s';
    } else if (RegExp(r'\b(?:2020s|20s|modern|new|latest|fresh)\b')
        .hasMatch(lower)) {
      eraHint = RegExp(r'\b2020s\b').hasMatch(lower) ? '2020s' : 'latest';
    } else if (RegExp(r'\b(classics?|old\s+school|retro|evergreen|golden|throwback)\b')
        .hasMatch(lower)) {
      eraHint = 'classic';
    }

    // 3. Tempo shift
    var tempoShift = TempoShift.neutral;
    if (RegExp(r'\b(slower|slow|down[\s-]?tempo|mellow|calm|soft|gentle|softer|laid[\s-]?back)\b')
        .hasMatch(lower)) {
      tempoShift = TempoShift.slower;
    } else if (RegExp(r'\b(faster|fast|upbeat|energetic|high[\s-]?energy|pump|tempo\s+up|harder)\b')
        .hasMatch(lower)) {
      tempoShift = TempoShift.faster;
    }

    // 4. Mood & sub-descriptor flags
    final isAcoustic = RegExp(
      r'\b(acoustic|unplugged|stripped|intimate|guitar)\b',
    ).hasMatch(lower);
    final isLateNight = RegExp(
      r'\b(late\s*night|midnight|after\s*hours|night\s*drive|2\s*am|3\s*am)\b',
    ).hasMatch(lower);

    RadioMoodBucket? targetMood;
    if (RegExp(r'\b(phonk|aggressive|rage|beast\s*mode|heavy)\b').hasMatch(lower)) {
      targetMood = RadioMoodBucket.aggressivePhonk;
      if (tempoShift == TempoShift.neutral) tempoShift = TempoShift.faster;
    } else if (RegExp(r'\b(party|club|dance|banger|hype|gym|workout|turnt|festive)\b')
        .hasMatch(lower)) {
      targetMood = RadioMoodBucket.partyHype;
      if (tempoShift == TempoShift.neutral) tempoShift = TempoShift.faster;
    } else if (RegExp(r'\b(sad|heartbreak|emotional|cry|breakup|melancholy|lonely|hurt|pain)\b')
        .hasMatch(lower)) {
      targetMood = RadioMoodBucket.sadEmotional;
      if (tempoShift == TempoShift.neutral) tempoShift = TempoShift.slower;
    } else if (RegExp(r'\b(romantic|love|date|crush|ishq|pyar|intimate)\b')
        .hasMatch(lower)) {
      targetMood = RadioMoodBucket.romantic;
    } else if (RegExp(r'\b(chill|pleasant|peaceful|relax|study|focus|breeze|lofi|lo-fi|vibe|smooth)\b')
            .hasMatch(lower) ||
        isAcoustic ||
        isLateNight) {
      targetMood = RadioMoodBucket.chillPleasant;
    }

    // 5. Keywords & artist hints
    final keywords = <String>[];
    for (final kw in _genreKeywords) {
      if (RegExp('\\b${RegExp.escape(kw)}\\b').hasMatch(lower) &&
          !keywords.contains(kw)) {
        keywords.add(kw);
      }
    }

    final artistHints = <String>[];
    for (final known in _knownArtists) {
      if (lower.contains(known) && !artistHints.contains(known)) {
        artistHints.add(known);
      }
    }
    for (final m in _artistHintRegex.allMatches(trimmed)) {
      final candidate = m.group(1)?.trim() ?? '';
      if (candidate.isEmpty) continue;
      final cLower = candidate.toLowerCase();
      if (_isStopwordPhrase(cLower)) continue;
      if (!artistHints.any((a) => a.toLowerCase() == cLower)) {
        artistHints.add(candidate);
      }
    }

    return VibeSteeringDirective(
      rawPrompt: trimmed,
      targetCohort: targetCohort,
      targetMood: targetMood,
      eraHint: eraHint,
      tempoShift: tempoShift,
      isAcousticUnplugged: isAcoustic,
      isLateNight: isLateNight,
      keywords: List<String>.unmodifiable(keywords),
      artistHints: List<String>.unmodifiable(artistHints),
    );
  }

  static bool _isStopwordPhrase(String s) {
    const words = <String>{
      'upbeat',
      'party',
      'acoustic',
      'unplugged',
      'chill',
      'sad',
      'romantic',
      'slower',
      'slow',
      'faster',
      'fast',
      'hype',
      'gym',
      'late night',
      'punjabi',
      'bollywood',
      'hindi',
      'english',
      'classic',
      'classics',
      'energy',
    };
    return words.contains(s.trim());
  }
}
