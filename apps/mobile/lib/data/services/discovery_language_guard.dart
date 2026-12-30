import '../../core/utils/track_normalization.dart';
import '../db/daos/discovery_dao.dart';
import '../models/track.dart';

/// User-selectable Language Dial values in Discovery Paradise.
enum DiscoveryLanguage {
  any,
  english,
  hindi,
  punjabi,
  instrumental;

  String get label => switch (this) {
    DiscoveryLanguage.any => 'Any',
    DiscoveryLanguage.english => 'English',
    DiscoveryLanguage.hindi => 'Hindi',
    DiscoveryLanguage.punjabi => 'Punjabi',
    DiscoveryLanguage.instrumental => 'Instrumental',
  };

  String get storageKey => name;

  static DiscoveryLanguage fromStorage(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'english' => DiscoveryLanguage.english,
      'hindi' => DiscoveryLanguage.hindi,
      'punjabi' => DiscoveryLanguage.punjabi,
      'instrumental' => DiscoveryLanguage.instrumental,
      _ => DiscoveryLanguage.any,
    };
  }
}

/// 4-layer classification bucket produced for every discovery candidate.
enum TrackLanguageClass {
  english,
  hindi,
  hinglish,
  punjabi,
  punjabiMixed,
  instrumental,
  unknown,
}

class TrackLanguageVerdict {
  const TrackLanguageVerdict({
    required this.languageClass,
    required this.confidence,
    required this.matchedLayer,
  });

  final TrackLanguageClass languageClass;
  final double confidence;
  final String matchedLayer;
}

/// Zero-cost 4-Layer Language Guard with explicit Hinglish / Code-Switched
/// preservation:
/// - **Layer 1:** Explicit source metadata (`track.language` from JioSaavn,
///   MusicBrainz work language, or YouTube caption language hint).
/// - **Layer 2:** Script (Devanagari / Gurmukhi) + curated Latin-script
///   Hinglish & Punjabi lexicon + instrumental detector.
/// - **Layer 3:** Local SQLite bilingual artist stats (`discovery_artist_languages`).
/// - **Layer 4:** Strict foreign-mismatch gate keeping Hinglish inside Hindi /
///   Punjabi feeds while strictly excluding Hindi/Hinglish/Punjabi from English.
abstract final class DiscoveryLanguageGuard {
  static final RegExp _devanagariRegex = RegExp(r'[\u0900-\u097F]');
  static final RegExp _gurmukhiRegex = RegExp(r'[\u0A00-\u0A7F]');
  static final RegExp _nonLatinScriptRegex = RegExp(
    r'[\u0600-\u06FF\u0B80-\u0BFF\u0C00-\u0C7F\u0C80-\u0CFF\u0D00-\u0D7F\u3040-\u30FF\u4E00-\u9FFF\uAC00-\uD7AF]',
  );
  static final RegExp _wordSplitRegex = RegExp(r'[^a-z0-9]+');

  static const Set<String> _hinglishLexicon = <String>{
    'mera', 'meri', 'mere', 'tere', 'tera', 'teri', 'dil', 'ishq', 'pyaar',
    'pyar', 'raat', 'khwab', 'khwaab', 'nahi', 'nahin', 'kyun', 'kyon', 'hai',
    'hain', 'hum', 'tum', 'tu', 'yaar', 'zindagi', 'shaam', 'safar', 'lamha',
    'lamhe', 'aankhein', 'aankhen', 'baarish', 'chahat', 'sukoon', 'waqt',
    'dard', 'khamoshi', 'junoon', 'husn', 'alag', 'aasmaan', 'aasman', 'kahan',
    'jaana', 'jaane', 'mahiya', 'sajna', 'duniya', 'pagal', 'gum', 'chaand',
    'chand', 'taare', 'mohabbat', 'khuda', 'rab', 'sanam', 'bewafa', 'sitare',
    'parinda', 'gul', 'kasoor', 'ranjha', 'heer', 'manzil', 'ishqan', 'ankh',
    'hawa', 'paani', 'sapna', 'sapne', 'subah', 'chaah', 'dhadkan', 'raaste',
    'saath', 'bina', 'deewana', 'aashiq', 'tanhai', 'yaad', 'yaadein', 'gham',
    'jahan', 'kabhi', 'abhi', 'phir', 'baar', 'kaash', 'baatein', 'nazrein',
    'chale', 'chalo', 'rooh', 'ishqzaade', 'khayaal', 'pal', 'aaj', 'kal',
    'mehfil', 'sheher', 'saawan', 'raazi', 'nasha', 'zaroorat', 'afaq',
    'geet', 'purana', 'purane', 'gaana', 'gaane', 'sangeet',
  };

  static const Set<String> _punjabiLexicon = <String>{
    'jatt', 'sohniye', 'kudi', 'munda', 'pind', 'yaari', 'gabru', 'channa',
    'ni', 've', 'tenu', 'mainu', 'sadda', 'tuhada', 'dilan', 'akhiyan', 'nach',
    'bhangra', 'patola', 'mitran', 'sardaar', 'phulkari', 'mahia', 'jatti',
    'velly', 'gaddi', 'mundeya', 'kudiyan', 'sardari', 'chan',
    'ranjhana', 'sohne', 'sohna', 'yaarian', 'tappe', 'boliyan', 'laavan',
    'dhol', 'wadde', 'chann', 'kaint', 'att', 'punjabi', 'punjab',
    'gal', 'gallan', 'sadde', 'tussi', 'assi', 'kitte', 'kithe', 'lagda',
    'lagdi', 'hove', 'vich', 'naal',
  };

  static const Set<String> _englishStopwords = <String>{
    'the', 'a', 'an', 'of', 'in', 'on', 'to', 'for', 'with', 'without', 'my',
    'your', 'our', 'you', 'me', 'we', 'us', 'love', 'night', 'nights', 'life',
    'time', 'down', 'up', 'out', 'all', 'away', 'back', 'never', 'always',
    'dream', 'dreams', 'heart', 'blue', 'fade', 'faded', 'lost', 'found',
    'stay', 'run', 'light', 'lights', 'dark', 'shadow', 'shadows', 'rain',
    'cold', 'warm', 'home', 'again', 'only', 'over', 'under', 'from', 'into',
    'through', 'song', 'sky', 'sun', 'moon', 'stars', 'girl', 'boy', 'city',
    'drive', 'slow', 'fast', 'good', 'bad', 'free', 'gone', 'wait', 'still',
    'it', 'is', 'be', 'are', 'was', 'were', 'not', 'no', 'so', 'but', 'and',
    'or', 'as', 'at', 'by', 'do', 'go', 'he', 'she', 'they', 'them', 'this',
    'that', 'what', 'when', 'where', 'who', 'why', 'how', 'can', 'will',
    'would', 'could', 'should', 'just', 'like', 'know', 'feel', 'want', 'need',
    'let', 'make', 'take', 'give', 'come', 'see', 'look', 'day', 'way',
    'world', 'eyes', 'mind', 'soul', 'fire', 'water', 'baby', 'dance', 'alone',
    'broken', 'crazy', 'forever', 'goodbye', 'hello', 'remember', 'tonight',
    'tomorrow', 'yesterday', 'everything', 'nothing', 'someone', 'nobody',
    'here', 'there', 'now', 'then', 'more', 'one', 'two', 'last', 'first',
    'new', 'old', 'high', 'low', 'wild', 'sweet', 'black', 'white', 'red',
    'gold', 'blood', 'tears', 'smile', 'cry', 'live', 'fall', 'fly', 'burn',
    'break', 'hold', 'kiss', 'touch', 'miss', 'save', 'walk', 'talk', 'sing',
    'play', 'sleep', 'wake',
  };

  static final RegExp _englishContractionRegex = RegExp(
    r"\b[a-z]+(?:'t|'s|'m|'re|'ve|'ll|'d)\b",
    caseSensitive: false,
  );
  static final RegExp _englishMorphRegex = RegExp(
    r'\b[a-z]{3,}(?:ing|tion|ness|ment|less|able|ight)\b',
    caseSensitive: false,
  );
  static final RegExp _southAsianDigraphOrSurnameRegex = RegExp(
    r'\b(?:singh|kumar|sharma|verma|kapoor|khan|kaur|gill|dosanjh|aujla|dhillon|patel|mishra|pandey|iyer|nair|reddy|rao|gupta|jain|bhatt|malhotra|desai|mehta|choudhary|tiwari|yadav|ansari|mirza|qureshi|siddiqui|ahmed|hussain|ali|arora|chopra|khanna|tandon|joshi|bajaj|sehgal|shergill|sandhu|brars?|bajwa|grewal|cheema|sohi|randhawa|virk|deol|bhatia)\b|\b[a-z]*(?:kh|gh(?!t)|dh|bh|jh)[a-z]*\b',
    caseSensitive: false,
  );
  static final RegExp _pureAsciiLatinRegex = RegExp(r'^[\x20-\x7E]+$');

  static const Set<String> _knownBilingualIndianIndieDhh = <String>{
    'prateek kuhad', 'anuv jain', 'ritviz', 'lifafa', 'seedhe maut',
    'talwiinder', 'ap dhillon', 'karan aujla', 'diljit dosanjh', 'divine',
    'kr na', 'krsna', 'raftaar', 'mc stan', 'hanumankind', 'king', 'mitraz',
    'aditya rikhari', 'bayaan', 'kaavish', 'abdul hannan', 'hassan raheem',
    'young stunners', 'talha anjum', 'talhah yunus', 'nucleya', 'when chai met toast',
    'the local train', 'parvaaz', 'peter cat recording co', 'oaff', 'savera',
    'darzi', 'chardiwari', 'chaar diwaari', 'yashraj', 'dhruv', 'arjun kanungo',
    'jasleen royal', 'zaeden', 'sush', 'yohan', 'shubh', 'sidhu moose wala',
    'gurinder gill', 'shinda kahlon', 'prem dhillon', 'navaan sandhu',
  };

  static const List<String> _instrumentalKeywords = <String>[
    'instrumental',
    'piano version',
    'ambient',
    'synthwave',
    'beat tape',
    'study beats',
    'lofi beats',
    'lo-fi beats',
    'acoustic instrumental',
    'karaoke',
    'background score',
    'soundscape',
  ];

  static bool isKnownBilingualArtist(String artistName) {
    final key = canonicalArtistKey(artistName);
    if (key.isEmpty) return false;
    return _knownBilingualIndianIndieDhh.contains(key);
  }

  /// Classifies [track] using Layers 1–3.
  static TrackLanguageVerdict classify(
    Track track, {
    String? metadataLanguageHint,
    ArtistLanguageStats? artistStats,
    String? moodHint,
  }) {
    final titleLower = track.title.toLowerCase();
    final albumLower = (track.album ?? '').toLowerCase();
    final combinedText = '$titleLower $albumLower';
    final rawCombined = '${track.title} ${track.album ?? ''} ${track.artist}';

    // Instrumental check first when explicit tag is present.
    final explicitLang = (metadataLanguageHint ?? track.language ?? '')
        .trim()
        .toLowerCase();
    if (explicitLang == 'instrumental' ||
        _instrumentalKeywords.any(combinedText.contains)) {
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.instrumental,
        confidence: 0.92,
        matchedLayer: 'layer2_instrumental',
      );
    }

    // Layer 2A: Native script detection (highest certainty).
    if (_devanagariRegex.hasMatch(rawCombined)) {
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.hindi,
        confidence: 0.98,
        matchedLayer: 'layer2_script_devanagari',
      );
    }
    if (_gurmukhiRegex.hasMatch(rawCombined)) {
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.punjabi,
        confidence: 0.98,
        matchedLayer: 'layer2_script_gurmukhi',
      );
    }
    if (_nonLatinScriptRegex.hasMatch(rawCombined)) {
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.unknown,
        confidence: 0.20,
        matchedLayer: 'layer2_other_script',
      );
    }

    // Tokenize Latin text for Hinglish / Punjabi / English scoring.
    final tokens = combinedText
        .split(_wordSplitRegex)
        .where((w) => w.length >= 2)
        .toList(growable: false);
    var hiHits = 0;
    var paHits = 0;
    var enHits = 0;
    for (final tok in tokens) {
      if (_punjabiLexicon.contains(tok)) paHits++;
      if (_hinglishLexicon.contains(tok)) hiHits++;
      if (_englishStopwords.contains(tok)) enHits++;
    }

    // Layer 1: Explicit source metadata (`track.language` from JioSaavn/MusicBrainz/YT captions).
    final artistIsBilingual =
        isKnownBilingualArtist(track.artist) ||
        (artistStats?.isBilingual ?? false);

    if (explicitLang == 'hindi' || explicitLang == 'hi') {
      if (enHits >= 1) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.hinglish,
          confidence: 0.93,
          matchedLayer: 'layer1_meta_hinglish',
        );
      }
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.hindi,
        confidence: 0.95,
        matchedLayer: 'layer1_meta_hindi',
      );
    }
    if (explicitLang == 'punjabi' || explicitLang == 'pa') {
      if (enHits >= 1 || hiHits >= 1) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.punjabiMixed,
          confidence: 0.93,
          matchedLayer: 'layer1_meta_punjabi_mixed',
        );
      }
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.punjabi,
        confidence: 0.95,
        matchedLayer: 'layer1_meta_punjabi',
      );
    }
    if (explicitLang == 'english' || explicitLang == 'en') {
      // Preserve code-switched Hinglish even when metadata lazily tags "english".
      if (hiHits >= 1) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.hinglish,
          confidence: 0.85,
          matchedLayer: 'layer2_lexicon_override_hinglish',
        );
      }
      if (paHits >= 2) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.punjabiMixed,
          confidence: 0.84,
          matchedLayer: 'layer2_lexicon_override_punjabi',
        );
      }
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.english,
        confidence: 0.92,
        matchedLayer: 'layer1_meta_english',
      );
    }

    // Layer 2B: Pure Latin-script Hinglish / Punjabi code-switching detection.
    if (paHits > hiHits && (paHits >= 2 || (paHits >= 1 && enHits == 0))) {
      return TrackLanguageVerdict(
        languageClass: enHits >= 1
            ? TrackLanguageClass.punjabiMixed
            : TrackLanguageClass.punjabi,
        confidence: paHits >= 2 ? 0.88 : 0.72,
        matchedLayer: 'layer2_punjabi_lexicon',
      );
    }
    if (hiHits >= 1) {
      return TrackLanguageVerdict(
        languageClass: enHits >= 1
            ? TrackLanguageClass.hinglish
            : TrackLanguageClass.hindi,
        confidence: hiHits >= 2 ? 0.89 : 0.75,
        matchedLayer: 'layer2_hinglish_lexicon',
      );
    }

    // Layer 3: Bilingual Indian indie/DHH artist cache (never hard-lock them
    // to a single language — evaluate cleanly with context!).
    if (artistIsBilingual) {
      final hasIndianHindiStats =
          artistStats != null &&
          (artistStats.hindiCount > 0 || artistStats.hinglishCount > 0);
      final hasPunjabiStats =
          artistStats != null && artistStats.punjabiCount > 0;
      if (enHits >= 2 && !hasIndianHindiStats && !hasPunjabiStats) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.english,
          confidence: 0.65,
          matchedLayer: 'layer3_bilingual_english_title',
        );
      }
      if (hasPunjabiStats && !hasIndianHindiStats) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.punjabiMixed,
          confidence: 0.70,
          matchedLayer: 'layer3_bilingual_punjabi',
        );
      }
      // Bilingual Indian indie/DHH artists often use short English titles for Hinglish songs.
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.hinglish,
        confidence: 0.68,
        matchedLayer: 'layer3_bilingual_hinglish',
      );
    }

    // Fallback: English stopword / morphology / contraction / non-South-Asian ASCII check.
    if (enHits >= 1 ||
        _englishContractionRegex.hasMatch(titleLower) ||
        _englishMorphRegex.hasMatch(titleLower)) {
      return TrackLanguageVerdict(
        languageClass: TrackLanguageClass.english,
        confidence: enHits >= 2 ? 0.80 : 0.66,
        matchedLayer: 'layer2_english_tokens',
      );
    }

    if (artistStats != null && artistStats.totalCount >= 2) {
      if (artistStats.hindiCount + artistStats.hinglishCount >
          artistStats.englishCount) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.hinglish,
          confidence: 0.66,
          matchedLayer: 'layer3_artist_stats_hi',
        );
      }
      if (artistStats.punjabiCount > artistStats.englishCount) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.punjabiMixed,
          confidence: 0.66,
          matchedLayer: 'layer3_artist_stats_pa',
        );
      }
      if (artistStats.englishCount >= 2) {
        return const TrackLanguageVerdict(
          languageClass: TrackLanguageClass.english,
          confidence: 0.72,
          matchedLayer: 'layer3_artist_stats_en',
        );
      }
    }

    if (_pureAsciiLatinRegex.hasMatch(rawCombined) &&
        !_southAsianDigraphOrSurnameRegex.hasMatch(rawCombined) &&
        !artistIsBilingual &&
        hiHits == 0 &&
        paHits == 0) {
      return const TrackLanguageVerdict(
        languageClass: TrackLanguageClass.english,
        confidence: 0.60,
        matchedLayer: 'layer2_ascii_english_fallback',
      );
    }

    return const TrackLanguageVerdict(
      languageClass: TrackLanguageClass.unknown,
      confidence: 0.30,
      matchedLayer: 'unknown',
    );
  }

  /// Layer 4 — Strict Foreign-Mismatch Gate with Explicit Hinglish Preservation.
  static bool allows({
    required DiscoveryLanguage selected,
    required TrackLanguageVerdict verdict,
    Track? track,
    ArtistLanguageStats? artistStats,
    String? moodHint,
  }) {
    if (selected == DiscoveryLanguage.any) return true;
    final cls = verdict.languageClass;

    switch (selected) {
      case DiscoveryLanguage.any:
        return true;

      case DiscoveryLanguage.hindi:
        // Explicitly preserve Hindi, Hinglish, and Indian indie/DHH crossover tracks.
        if (cls == TrackLanguageClass.hindi ||
            cls == TrackLanguageClass.hinglish ||
            cls == TrackLanguageClass.punjabiMixed) {
          return true;
        }
        if (track != null &&
            (isKnownBilingualArtist(track.artist) ||
                (artistStats?.isBilingual ?? false)) &&
            cls != TrackLanguageClass.instrumental) {
          return true;
        }
        // Strictly exclude pure English-only and unknown foreign tracks.
        return false;

      case DiscoveryLanguage.punjabi:
        if (cls == TrackLanguageClass.punjabi ||
            cls == TrackLanguageClass.punjabiMixed) {
          return true;
        }
        if (cls == TrackLanguageClass.hinglish &&
            track != null &&
            (isKnownBilingualArtist(track.artist) ||
                (artistStats?.punjabiCount ?? 0) > 0)) {
          return true;
        }
        return false;

      case DiscoveryLanguage.english:
        // Strictly exclude Hindi, Hinglish, and Punjabi from English feeds.
        return cls == TrackLanguageClass.english && verdict.confidence >= 0.55;

      case DiscoveryLanguage.instrumental:
        return cls == TrackLanguageClass.instrumental;
    }
  }
}
