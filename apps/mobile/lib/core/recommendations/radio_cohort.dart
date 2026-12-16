import 'dart:math' as math;

import '../../data/models/track.dart';

/// Language / cultural cohort classification used by [RadioService] to keep
/// radio mixes strictly locked to the seed track's sonic & language world.
enum RadioCohort {
  hindiBollywood('hindi_bollywood'),
  punjabi('punjabi'),
  regionalIndian('regional_indian'),
  englishWestern('english_western'),
  kpop('kpop'),
  latin('latin'),
  instrumental('instrumental');

  const RadioCohort(this.id);
  final String id;

  bool get isIndianFamily =>
      this == RadioCohort.hindiBollywood ||
      this == RadioCohort.punjabi ||
      this == RadioCohort.regionalIndian;
}

/// Mood / vibe lane used alongside [RadioCohort] so party seeds play upbeat
/// tracks, sad seeds play heartbreak tracks, and chill seeds stay pleasant.
enum RadioMoodBucket {
  partyHype('party_hype'),
  sadEmotional('sad_emotional'),
  chillPleasant('chill_pleasant'),
  romantic('romantic'),
  aggressivePhonk('aggressive_phonk');

  const RadioMoodBucket(this.id);
  final String id;
}

/// Pure, allocation-light classifier + mood lock helper shared by [RadioService]
/// and unit tests.
abstract final class RadioCohortClassifier {
  static final RegExp _devanagariRegex = RegExp(r'[\u0900-\u097F]');
  static final RegExp _gurmukhiRegex = RegExp(r'[\u0A00-\u0A7F]');
  static final RegExp _regionalIndianScriptRegex = RegExp(
    r'[\u0980-\u09FF\u0A80-\u0DFF]',
  );
  static final RegExp _hangulRegex = RegExp(r'[\uAC00-\uD7AF\u1100-\u11FF]');

  static const Set<String> _punjabiTokens = <String>{
    'karan aujla',
    'diljit dosanjh',
    'ap dhillon',
    'sidhu moose wala',
    'shubh',
    'talwiinder',
    'prem dhillon',
    'navaan sandhu',
    'cheema y',
    'arjan dhillon',
    'parmish verma',
    'amrit maan',
    'nirvair pannu',
    'prophec',
    'the prophec',
    'jass manak',
    'harrdy sandhu',
    'guru randhawa',
    'b praak',
    'ammy virk',
    'gippy grewal',
    'satinder sartaaj',
    'garry sandhu',
    'mankirt aulakh',
    'jordan sandhu',
    'nimrat khaira',
    'sunanda sharma',
    'speed records',
    'white hill music',
    'geet mp3',
    'rehaan records',
    'brown munde',
    'excuses',
    'softly',
    'admirin',
    'wavy',
    'punjabi',
    'bhangra',
    'patiala',
    'jatt',
    'patola',
  };

  static const Set<String> _hindiBollywoodTokens = <String>{
    'arijit singh',
    'pritam',
    'shreya ghoshal',
    'atif aslam',
    'king',
    'anuv jain',
    'prateek kuhad',
    'vishal-shekhar',
    'vishal dadlani',
    'shekhar ravjiani',
    'mohit chauhan',
    'sonu nigam',
    'kk',
    'darshan raval',
    'jubin nautiyal',
    'amit trivedi',
    'mithoon',
    'sachin-jigar',
    'salim-sulaiman',
    'armaan malik',
    'neha kakkar',
    'badshah',
    'honey singh',
    'yo yo honey singh',
    'raftaar',
    'ikigai',
    'divine',
    'kr\$na',
    'seedhe maut',
    'tanishk bagchi',
    'qaran',
    'jasleen royal',
    'sachet tandon',
    'parampara',
    'kumar sanu',
    'udit narayan',
    'alka yagnik',
    'sunidhi chauhan',
    'shankar mahadevan',
    'raghav chaitanya',
    't-series',
    'desi melodies',
    'sony music india',
    'zee music',
    'yrf',
    'saregama',
    'tips official',
    'bollywood',
    'hindi',
    'tareefan',
    'veere di wedding',
    'kesariya',
    'tum hi ho',
    'channa mereya',
    'apna bana le',
    'raataan lambiyan',
    'ishq',
    'pyaar',
    'dilbar',
    'mohabbat',
    'aashiqui',
    'kabir singh',
    'brahmastra',
    'jawan',
    'pathaan',
    'rockstar',
  };

  static const Set<String> _regionalIndianTokens = <String>{
    'anirudh',
    'a.r. rahman',
    'ar rahman',
    'ilaiyaraaja',
    'devi sri prasad',
    'thaman s',
    'sid sriram',
    'santhosh narayanan',
    'aditya gadhvi',
    'jigardan',
    'kinjal dave',
    'ajay-atul',
    'anupam roy',
    'vijay prakash',
    'k.s. chithra',
    'tamil',
    'telugu',
    'gujarati',
    'marathi',
    'bengali',
    'kannada',
    'malayalam',
    'bhojpuri',
    'garba',
    'kollywood',
    'tollywood',
  };

  static const Set<String> _englishWesternArtistTokens = <String>{
    'the weeknd',
    'coldplay',
    'ed sheeran',
    'travis scott',
    'drake',
    'taylor swift',
    'billie eilish',
    'dua lipa',
    'bruno mars',
    'post malone',
    'ariana grande',
    'kendrick lamar',
    'eminem',
    'justin bieber',
    'shawn mendes',
    '21 savage',
    'metro boomin',
    'daft punk',
    'maroon 5',
    'linkin park',
    'imagine dragons',
    'sabrina carpenter',
    'sza',
    'frank ocean',
  };

  static const Set<String> _kpopTokens = <String>{
    'bts',
    'blackpink',
    'stray kids',
    'newjeans',
    'twice',
    'seventeen',
    'exo',
    'jung kook',
    'jungkook',
    'jimin',
    'jennie',
    'aespa',
    'itzy',
    'ive',
    'le sserafim',
    'k-pop',
    'kpop',
    'korean',
  };

  static const Set<String> _latinTokens = <String>{
    'bad bunny',
    'shakira',
    'j balvin',
    'karol g',
    'maluma',
    'daddy yankee',
    'peso pluma',
    'rauw alejandro',
    'rosalia',
    'luis fonsi',
    'ozuna',
    'feid',
    'reggaeton',
    'bachata',
    'latin',
    'espanol',
    'spanish',
  };

  static const Set<String> _instrumentalTokens = <String>{
    'instrumental',
    'lofi beats',
    'piano solo',
    'acoustic guitar instrumental',
    'ambient study',
    'synthwave',
    'nocturne',
    'sonata',
    'orchestral score',
  };

  static const Set<String> _partyMoodTokens = <String>{
    'party',
    'dance',
    'club',
    'upbeat',
    'hype',
    'banger',
    'straight up',
    'tareefan',
    'bom diggy',
    'patola',
    'brown munde',
    'gaddi',
    'swag',
    'bhangra',
    'disco',
    'dj',
    'pump',
    'saturday',
    'friday',
    'nach',
    'daaru',
    'tauba tauba',
    'on top',
    'wavy',
    'softly',
    'antidote',
    'admirin',
    'kar gayi chull',
    'making memories',
    '52 bars',
    'winning speech',
    'gangsta',
    'blinding lights',
    'starboy',
  };

  static const Set<String> _sadMoodTokens = <String>{
    'sad',
    'heartbreak',
    'bewafa',
    'judai',
    'yaad',
    'dard',
    'rona',
    'tadap',
    'lonely',
    'tears',
    'broken',
    'hurt',
    'pain',
    'channa mereya',
    'agar tum saath ho',
    'humdard',
    'alvida',
    'bhula dena',
    'khairiyat',
    'phir bhi tumko',
    'qismat',
    'pachtaoge',
    'mann bharya',
    'tu hai kahan',
  };

  static const Set<String> _romanticMoodTokens = <String>{
    'ishq',
    'pyaar',
    'mohabbat',
    'love',
    'romance',
    'romantic',
    'kesariya',
    'apna bana le',
    'raataan lambiyan',
    'tum hi ho',
    'tera ban jaunga',
    'raabta',
    'zaalima',
    'tere sang yaara',
    'perfect',
    'lover',
    'tu jaane na',
  };

  static const Set<String> _chillMoodTokens = <String>{
    'chill',
    'acoustic',
    'lofi',
    'unplugged',
    'husn',
    'jo tum mere ho',
    'baarishein',
    'anuv jain',
    'prateek kuhad',
    'smooth',
    'pleasant',
    'sunset',
    'midnight',
    'soft',
    'mellow',
    'ilahi',
    'kabira',
    'breeze',
  };

  static const Set<String> _aggressivePhonkTokens = <String>{
    'phonk',
    'drill',
    '295',
    'levels',
    'moose',
    'trap',
    'dark',
    'flex',
    'undefeated',
    'gangster',
    'sigma',
    'hardcore',
  };

  static RegExp _compileTokenMatcher(Set<String> tokens) {
    final parts = tokens
        .map((token) {
          final escaped = RegExp.escape(token);
          return token.length <= 3 ? '\\b$escaped\\b' : escaped;
        })
        .join('|');
    return RegExp('(?:$parts)');
  }

  static final RegExp _kpopMatcher = _compileTokenMatcher(_kpopTokens);
  static final RegExp _punjabiMatcher = _compileTokenMatcher(_punjabiTokens);
  static final RegExp _hindiBollywoodMatcher = _compileTokenMatcher(
    _hindiBollywoodTokens,
  );
  static final RegExp _regionalIndianMatcher = _compileTokenMatcher(
    _regionalIndianTokens,
  );
  static final RegExp _englishWesternMatcher = _compileTokenMatcher(
    _englishWesternArtistTokens,
  );
  static final RegExp _latinMatcher = _compileTokenMatcher(_latinTokens);
  static final RegExp _instrumentalMatcher = _compileTokenMatcher(
    _instrumentalTokens,
  );
  static final RegExp _sadMoodMatcher = _compileTokenMatcher(_sadMoodTokens);
  static final RegExp _aggressivePhonkMatcher = _compileTokenMatcher(
    _aggressivePhonkTokens,
  );
  static final RegExp _partyMoodMatcher = _compileTokenMatcher(
    _partyMoodTokens,
  );
  static final RegExp _chillMoodMatcher = _compileTokenMatcher(
    _chillMoodTokens,
  );
  static final RegExp _romanticMoodMatcher = _compileTokenMatcher(
    _romanticMoodTokens,
  );

  static RadioCohort? _cohortFromExplicitLanguage(String? rawLang) {
    final lang = rawLang?.trim().toLowerCase() ?? '';
    if (lang.isEmpty) return null;
    if (lang.contains('punjab')) return RadioCohort.punjabi;
    if (lang.contains('hindi') || lang.contains('urdu')) {
      return RadioCohort.hindiBollywood;
    }
    if (lang.contains('tamil') ||
        lang.contains('telugu') ||
        lang.contains('gujarati') ||
        lang.contains('marathi') ||
        lang.contains('bengali') ||
        lang.contains('kannada') ||
        lang.contains('malayalam') ||
        lang.contains('bhojpuri') ||
        lang.contains('odia') ||
        lang.contains('haryanvi')) {
      return RadioCohort.regionalIndian;
    }
    if (lang.contains('korean')) return RadioCohort.kpop;
    if (lang.contains('spanish') ||
        lang.contains('latin') ||
        lang.contains('portuguese')) {
      return RadioCohort.latin;
    }
    if (lang.contains('english')) return RadioCohort.englishWestern;
    return null;
  }

  /// Classifies [track] using explicit provider metadata (`track.language`),
  /// Unicode script, artist/label tables, and optional [radioNeighbors]
  /// consensus from YT Music `RDAMVM` / JioSaavn Radio so English-titled
  /// Punjabi/Hindi songs (e.g. "Straight Up" by Karan Aujla) never misclassify.
  static RadioCohort classify(Track track, {List<Track>? radioNeighbors}) {
    final text = '${track.title} ${track.artist} ${track.album ?? ''}';
    if (_devanagariRegex.hasMatch(text)) return RadioCohort.hindiBollywood;
    if (_gurmukhiRegex.hasMatch(text)) return RadioCohort.punjabi;
    if (_regionalIndianScriptRegex.hasMatch(text)) {
      return RadioCohort.regionalIndian;
    }
    if (_hangulRegex.hasMatch(text)) return RadioCohort.kpop;

    final lower = text.toLowerCase();

    // Strong artist/label classification runs BEFORE generic 'english' language tags
    // so Hinglish/English-titled Indian hits stay in their true cultural cohort.
    if (_kpopMatcher.hasMatch(lower)) return RadioCohort.kpop;
    if (_punjabiMatcher.hasMatch(lower)) return RadioCohort.punjabi;
    if (_hindiBollywoodMatcher.hasMatch(lower)) {
      return RadioCohort.hindiBollywood;
    }
    if (_regionalIndianMatcher.hasMatch(lower)) {
      return RadioCohort.regionalIndian;
    }
    if (_englishWesternMatcher.hasMatch(lower)) {
      return RadioCohort.englishWestern;
    }

    final explicitCohort = _cohortFromExplicitLanguage(track.language);
    if (explicitCohort != null) {
      return explicitCohort;
    }

    if (_latinMatcher.hasMatch(lower)) return RadioCohort.latin;
    if (_instrumentalMatcher.hasMatch(lower)) {
      return RadioCohort.instrumental;
    }

    // Native Radio neighbor consensus when seed metadata alone has an English title
    if (radioNeighbors != null && radioNeighbors.isNotEmpty) {
      final counts = <RadioCohort, int>{};
      for (final neighbor in radioNeighbors.take(12)) {
        final nCohort = classify(neighbor);
        if (nCohort != RadioCohort.englishWestern) {
          counts[nCohort] = (counts[nCohort] ?? 0) + 1;
        }
      }
      if (counts.isNotEmpty) {
        final top = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
        if (top.value >= math.max(3, (radioNeighbors.length * 0.35).ceil())) {
          return top.key;
        }
      }
    }

    if (track.source == 'jiosaavn') {
      return RadioCohort.hindiBollywood;
    }
    return RadioCohort.englishWestern;
  }

  /// Classifies [track]'s primary mood lane so Radio mixes keep Party -> Party,
  /// Sad -> Sad, and Chill -> Chill consistency.
  static RadioMoodBucket classifyMood(Track track, {List<Track>? radioNeighbors}) {
    final lower = '${track.title} ${track.artist} ${track.album ?? ''}'.toLowerCase();
    if (_sadMoodMatcher.hasMatch(lower)) {
      return RadioMoodBucket.sadEmotional;
    }
    if (_aggressivePhonkMatcher.hasMatch(lower)) {
      return RadioMoodBucket.aggressivePhonk;
    }
    if (_partyMoodMatcher.hasMatch(lower)) {
      return RadioMoodBucket.partyHype;
    }
    if (_chillMoodMatcher.hasMatch(lower)) {
      return RadioMoodBucket.chillPleasant;
    }
    if (_romanticMoodMatcher.hasMatch(lower)) {
      return RadioMoodBucket.romantic;
    }

    // Check native neighbor majority mood when title doesn't specify mood tokens
    if (radioNeighbors != null && radioNeighbors.isNotEmpty) {
      final counts = <RadioMoodBucket, int>{};
      for (final neighbor in radioNeighbors.take(10)) {
        final nm = classifyMood(neighbor);
        counts[nm] = (counts[nm] ?? 0) + 1;
      }
      if (counts.isNotEmpty) {
        final top = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
        if (top.value >= 3) return top.key;
      }
    }

    // Artist & duration heuristics: modern Punjabi rap/pop <= 3.6 min leans upbeat/party
    final cohort = classify(track);
    if (cohort == RadioCohort.punjabi &&
        (track.durationMs == 0 || track.durationMs <= 220000)) {
      return RadioMoodBucket.partyHype;
    }
    if (track.durationMs >= 265000) {
      return RadioMoodBucket.chillPleasant;
    }
    return RadioMoodBucket.chillPleasant;
  }

  /// Returns `1.0` for exact mood match, positive fractional compatibility for
  /// adjacent moods, or `-1.0` when opposing (e.g. Sad vs Party).
  static double moodMatchScore(RadioMoodBucket seed, RadioMoodBucket candidate) {
    if (seed == candidate) return 1.0;
    return switch ((seed, candidate)) {
      (RadioMoodBucket.partyHype, RadioMoodBucket.aggressivePhonk) ||
      (RadioMoodBucket.aggressivePhonk, RadioMoodBucket.partyHype) => 0.55,
      (RadioMoodBucket.chillPleasant, RadioMoodBucket.romantic) ||
      (RadioMoodBucket.romantic, RadioMoodBucket.chillPleasant) => 0.70,
      (RadioMoodBucket.sadEmotional, RadioMoodBucket.romantic) ||
      (RadioMoodBucket.romantic, RadioMoodBucket.sadEmotional) => 0.60,
      _ => -1.0,
    };
  }

  /// Returns `true` ONLY when [candidate] sits in an adjacent cultural sub-cohort
  /// (e.g. Punjabi inside Bollywood, or Latin inside English Western).
  static bool isAdjacentCohort(RadioCohort seed, RadioCohort candidate) {
    if (seed == candidate) return false;
    if ((seed == RadioCohort.hindiBollywood &&
            candidate == RadioCohort.punjabi) ||
        (seed == RadioCohort.punjabi &&
            candidate == RadioCohort.hindiBollywood)) {
      return true;
    }
    if ((seed == RadioCohort.englishWestern &&
            candidate == RadioCohort.latin) ||
        (seed == RadioCohort.latin &&
            candidate == RadioCohort.englishWestern)) {
      return true;
    }
    return false;
  }

  /// Strictly enforces zero cross-family bleed: Indian cohorts NEVER admit
  /// Western English / K-Pop / Latin favorites, and vice versa.
  static bool isHardAllowedCohort(RadioCohort seed, RadioCohort candidate) {
    if (seed == candidate) return true;
    if (seed.isIndianFamily) {
      return candidate.isIndianFamily && isAdjacentCohort(seed, candidate);
    }
    return isAdjacentCohort(seed, candidate);
  }

  /// Lightweight energy/tempo similarity (`0.0 .. 1.0`).
  static double estimateVibeCompatibility(Track seed, Track candidate) {
    final seedMood = classifyMood(seed);
    final candMood = classifyMood(candidate);
    final mScore = moodMatchScore(seedMood, candMood);
    var score = mScore > 0 ? 0.5 + (mScore * 0.45) : 0.15;
    if (seed.durationMs > 0 && candidate.durationMs > 0) {
      final diffRatio =
          (seed.durationMs - candidate.durationMs).abs() /
          math.max(seed.durationMs, candidate.durationMs);
      if (diffRatio <= 0.25) {
        score += 0.1;
      } else if (diffRatio >= 0.5) {
        score -= 0.15;
      }
    }
    return score.clamp(0.0, 1.0);
  }
}
