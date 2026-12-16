/// Unified Spider-Man soundtrack & theme Easter egg detector ported from
/// Desktop (`spiderManEasterEgg.ts`).
enum SpiderManEra { tasm2, raimi, mcu, spiderverse }

class _TrackRule {
  const _TrackRule(
    this.title, {
    this.artists = const <String>[],
    this.exactTitle = false,
  });

  final String title;
  final List<String> artists;
  final bool exactTitle;
}

String _normalizeMeta(String? input) {
  if (input == null || input.trim().isEmpty) return '';
  var text = input.toLowerCase();
  // Strip common Latin diacritics manually for pure-Dart portability.
  const accents = <String, String>{
    'á': 'a',
    'à': 'a',
    'â': 'a',
    'ä': 'a',
    'ã': 'a',
    'å': 'a',
    'é': 'e',
    'è': 'e',
    'ê': 'e',
    'ë': 'e',
    'í': 'i',
    'ì': 'i',
    'î': 'i',
    'ï': 'i',
    'ó': 'o',
    'ò': 'o',
    'ô': 'o',
    'ö': 'o',
    'õ': 'o',
    'ø': 'o',
    'ú': 'u',
    'ù': 'u',
    'û': 'u',
    'ü': 'u',
    'ñ': 'n',
    'ç': 'c',
  };
  accents.forEach((k, v) => text = text.replaceAll(k, v));

  return text
      .replaceAll(RegExp("['’`]"), '')
      .replaceAll('&', ' and ')
      .replaceAll(r'$', 's')
      .replaceAll(RegExp(r'\((?:feat|ft|with)\.?[^)]*\)', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
      .replaceAll(
        RegExp(
          r'\((?:remaster(?:ed)?(?:\s*\d+)?|deluxe[^)]*|explicit|single version|album version|original motion picture[^)]*)\)',
          caseSensitive: false,
        ),
        ' ',
      )
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

bool _matchesRules(
  String normTitle,
  String normArtist,
  List<_TrackRule> rules,
) {
  if (normTitle.isEmpty) return false;
  for (final rule in rules) {
    final titleMatched = rule.exactTitle
        ? normTitle == rule.title || normTitle.startsWith('${rule.title} ')
        : normTitle == rule.title || normTitle.contains(rule.title);
    if (!titleMatched) continue;
    if (rule.artists.isEmpty) return true;
    if (normArtist.isNotEmpty &&
        rule.artists.any((a) => normArtist.contains(a))) {
      return true;
    }
  }
  return false;
}

const _spiderverseRules = <_TrackRule>[
  _TrackRule('sunflower', artists: ['post malone', 'swae lee']),
  _TrackRule('whats up danger'),
  _TrackRule(
    'scared of the dark',
    artists: ['lil wayne', 'ty dolla', 'xxxtentacion'],
  ),
  _TrackRule(
    'elevate',
    artists: ['dj khalil', 'denzel curry', 'ynw melly', 'sway'],
  ),
  _TrackRule('start a riot', artists: ['duckwrth', 'shaboozey']),
  _TrackRule('hide', artists: ['juice wrld', 'seezyn']),
  _TrackRule('memories', artists: ['thutmose']),
  _TrackRule('way up', artists: ['jaden']),
  _TrackRule('invincible', artists: ['amine']),
  _TrackRule(
    'annihilate',
    artists: ['metro boomin', 'swae lee', 'lil wayne', 'offset'],
  ),
  _TrackRule('am i dreaming', artists: ['metro boomin', 'asap rocky', 'roisee']),
  _TrackRule(
    'calling',
    artists: ['metro boomin', 'swae lee', 'nav', 'a boogie'],
  ),
  _TrackRule('self love', artists: ['metro boomin', 'coi leray']),
  _TrackRule('mona lisa', artists: ['dominic fike']),
  _TrackRule('hummingbird', artists: ['metro boomin', 'james blake']),
  _TrackRule('silk and cologne', artists: ['ei8ht', 'offset', 'metro boomin']),
  _TrackRule(
    'link up',
    artists: ['metro boomin', 'don toliver', 'wizkid', 'beam'],
  ),
  _TrackRule(
    'nonviolent communication',
    artists: ['metro boomin', 'james blake', 'asap rocky', '21 savage'],
  ),
  _TrackRule('nas morales'),
  _TrackRule(
    'all the way live',
    artists: ['metro boomin', 'future', 'lil uzi'],
  ),
  _TrackRule('danger spider', artists: ['offset', 'jid']),
  _TrackRule('home', artists: ['metro boomin', 'don toliver', 'lil uzi']),
];

const _mcuRules = <_TrackRule>[
  _TrackRule('left hand free', artists: ['alt j', 'altj']),
  _TrackRule('blitzkrieg bop', artists: ['ramones']),
  _TrackRule(
    'save it for later',
    artists: ['english beat', 'the beat', 'beat'],
  ),
  _TrackRule('a message to you rudy', artists: ['specials']),
  _TrackRule('i wanna be your boyfriend', artists: ['ramones']),
  _TrackRule('spider man homecoming suite'),
  _TrackRule('i wanna be sedated', artists: ['ramones']),
  _TrackRule('cant you hear me knocking', artists: ['rolling stones']),
  _TrackRule('time to pretend', artists: ['mgmt']),
  _TrackRule('the underdog', artists: ['spoon']),
  _TrackRule('space age love song', artists: ['flock of seagulls']),
  _TrackRule('back in black', artists: ['ac dc', 'acdc']),
  _TrackRule('bongo cha cha cha', artists: ['caterina valente']),
  _TrackRule('town called malice', artists: ['the jam', 'jam']),
  _TrackRule('vacation', artists: ['go gos', 'gogos']),
  _TrackRule('oh yeah', artists: ['steve lacy']),
  _TrackRule('loser', artists: ['tame impala']),
];

const _raimiRules = <_TrackRule>[
  _TrackRule('hero', artists: ['chad kroeger', 'josey scott'], exactTitle: true),
  _TrackRule('vindicated', artists: ['dashboard confessional']),
  _TrackRule('signal fire', artists: ['snow patrol']),
  _TrackRule('hold on', artists: ['jet'], exactTitle: true),
  _TrackRule('ordinary', artists: ['train'], exactTitle: true),
  _TrackRule('we are', artists: ['ana johnsson'], exactTitle: true),
  _TrackRule('drive that funky soul', artists: ['james brown']),
  _TrackRule('raindrops keep fallin', artists: ['thomas']),
  _TrackRule('what were all about', artists: ['sum 41']),
  _TrackRule('gifts and curses', artists: ['yellowcard']),
];

const _tasmRules = <_TrackRule>[
  _TrackRule('gone gone gone', artists: ['phillip phillips']),
  _TrackRule('its on again', artists: ['alicia keys', 'kendrick lamar']),
  _TrackRule('honest', artists: ['neighbourhood'], exactTitle: true),
  _TrackRule('song for zula', artists: ['phosphorescent']),
  _TrackRule('here', artists: ['pharrell'], exactTitle: true),
  _TrackRule('thats my man', artists: ['liz']),
  _TrackRule('my enemy', artists: ['hans zimmer', 'pharrell']),
  _TrackRule('til kingdom come', artists: ['coldplay']),
];

/// Returns the matching Spider-Man film era for a track, or `null` otherwise.
SpiderManEra? getSpiderManEra({
  String? title,
  String? artist,
  String? album,
}) {
  final normTitle = _normalizeMeta(title);
  final normArtist = _normalizeMeta(artist);
  final normAlbum = _normalizeMeta(album);
  final combinedTitleAlbum = '$normTitle $normAlbum'.trim();
  final combinedAll = '$normTitle $normArtist $normAlbum'.trim();

  if (combinedAll.isEmpty) return null;

  if (combinedTitleAlbum.contains('spider verse') ||
      combinedTitleAlbum.contains('spiderverse') ||
      combinedTitleAlbum.contains('into the spider') ||
      combinedTitleAlbum.contains('across the spider') ||
      combinedTitleAlbum.contains('beyond the spider') ||
      combinedAll.contains('miles morales') ||
      (combinedTitleAlbum.contains('prowler') &&
          (combinedAll.contains('daniel pemberton') ||
              combinedAll.contains('spider') ||
              combinedTitleAlbum.contains('the prowler'))) ||
      _matchesRules(normTitle, normArtist, _spiderverseRules)) {
    return SpiderManEra.spiderverse;
  }

  if (combinedTitleAlbum.contains('homecoming') ||
      combinedTitleAlbum.contains('far from home') ||
      combinedTitleAlbum.contains('no way home') ||
      combinedTitleAlbum.contains('arachnoverture') ||
      (normArtist.contains('michael giacchino') &&
          (normTitle.contains('spider') || normAlbum.contains('spider'))) ||
      _matchesRules(normTitle, normArtist, _mcuRules)) {
    return SpiderManEra.mcu;
  }

  if (combinedTitleAlbum.contains('amazing spider man') ||
      combinedTitleAlbum.contains('amazing spiderman') ||
      combinedTitleAlbum.contains('tasm') ||
      combinedTitleAlbum.contains('electro suite') ||
      combinedTitleAlbum.contains('youre that spider guy') ||
      _matchesRules(normTitle, normArtist, _tasmRules)) {
    return SpiderManEra.tasm2;
  }

  if (combinedTitleAlbum.contains('spider man 2') ||
      combinedTitleAlbum.contains('spiderman 2') ||
      combinedTitleAlbum.contains('spider man 3') ||
      combinedTitleAlbum.contains('spiderman 3') ||
      combinedTitleAlbum.contains('black suit theme') ||
      combinedTitleAlbum.contains('responsibility theme') ||
      (normArtist.contains('danny elfman') &&
          (normTitle.contains('spider') || normAlbum.contains('spider'))) ||
      (normArtist.contains('christopher young') &&
          (normTitle.contains('spider') || normAlbum.contains('spider'))) ||
      _matchesRules(normTitle, normArtist, _raimiRules)) {
    return SpiderManEra.raimi;
  }

  if (combinedTitleAlbum.contains('spider man') ||
      combinedTitleAlbum.contains('spiderman')) {
    return SpiderManEra.tasm2;
  }

  return null;
}

/// Returns `true` when the given track belongs to the Spider-Man soundtrack
/// Easter egg roster.
bool isSpiderManTrack({String? title, String? artist, String? album}) {
  return getSpiderManEra(title: title, artist: artist, album: album) != null;
}
