import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// A pre-compiled contextual emoji + accent hue matched to a lyric word.
@immutable
class EmojiMatch {
  const EmojiMatch({
    required this.id,
    required this.emoji,
    required this.accentColor,
  });

  final String id;
  final String emoji;
  final Color accentColor;
}

class _EmojiGroup {
  const _EmojiGroup(this.id, this.emoji, this.accentColor, this.words);

  final String id;
  final String emoji;
  final Color accentColor;
  final List<String> words;
}

const List<_EmojiGroup> _groups = <_EmojiGroup>[
  _EmojiGroup('fire', '🔥', Color(0xFFFF5722), <String>['fire', 'flame', 'flames', 'blaze', 'blazing', 'burn', 'burning', 'burned', 'burnt', 'spark', 'sparks', 'ember', 'embers', 'inferno', 'ash', 'ashes', 'smoke', 'hot', 'heat', 'ignite', 'match', 'wildfire']),
  _EmojiGroup('ocean', '🌊', Color(0xFF00B0FF), <String>['water', 'ocean', 'oceans', 'sea', 'seas', 'river', 'rivers', 'stream', 'lake', 'lakes', 'wave', 'waves', 'tide', 'tides', 'flow', 'flowing', 'drown', 'drowning', 'splash', 'current', 'deep', 'depths', 'coast', 'shore', 'tsunami']),
  _EmojiGroup('rain', '🌧️', Color(0xFF4FC3F7), <String>['rain', 'raining', 'rainy', 'drop', 'drops', 'teardrop', 'teardrops', 'pour', 'pouring', 'poured', 'drip', 'dripping', 'wet', 'shower', 'showers', 'downpour']),
  _EmojiGroup('sun', '☀️', Color(0xFFFFD600), <String>['sun', 'sunny', 'sunshine', 'daylight', 'day', 'days', 'dawn', 'sunrise', 'sunset', 'bright', 'summer', 'noon', 'midday', 'solar', 'ray', 'rays', 'beam']),
  _EmojiGroup('moon', '🌙', Color(0xFFFFF59D), <String>['moon', 'moons', 'midnight', 'night', 'nights', 'nighttime', 'lunar', 'crescent', 'dark', 'darkness', 'evening', 'dusk', 'twilight', 'shadow', 'shadows']),
  _EmojiGroup('star', '⭐', Color(0xFFFFEB3B), <String>['star', 'stars', 'starboy', 'superstar', 'galaxy', 'space', 'universe', 'cosmos', 'starlight', 'astronomy', 'planet', 'planets', 'shining']),
  _EmojiGroup('cloud', '☁️', Color(0xFFB0BEC5), <String>['cloud', 'clouds', 'cloudy', 'sky', 'skies', 'fog', 'foggy', 'mist', 'misty', 'haze', 'overcast', 'grey', 'gray', 'vapor', 'skyline', 'air']),
  _EmojiGroup('snow', '❄️', Color(0xFF81D4FA), <String>['snow', 'snowing', 'snowy', 'cold', 'colder', 'coldest', 'freeze', 'freezing', 'frozen', 'winter', 'frost', 'frosty', 'chill', 'chilly', 'polar', 'glacier', 'blizzard']),
  _EmojiGroup('wind', '💨', Color(0xFFCFD8DC), <String>['wind', 'windy', 'breeze', 'air', 'gust', 'blow', 'blowing', 'blown', 'breath', 'breathe', 'breathing', 'tornado', 'hurricane', 'cyclone']),
  _EmojiGroup('lightning', '⚡', Color(0xFFFFEA00), <String>['lightning', 'thunder', 'thunderstorm', 'bolt', 'electric', 'electricity', 'shock', 'energy', 'voltage', 'power', 'flash', 'strike']),
  _EmojiGroup('rose', '🌹', Color(0xFFE91E63), <String>['rose', 'roses', 'thorn', 'thorns', 'redrose']),
  _EmojiGroup('flower', '🌸', Color(0xFFF48FB1), <String>['flower', 'flowers', 'bloom', 'blooming', 'bloomed', 'blossom', 'blossoms', 'petal', 'petals', 'spring', 'violet', 'poppy', 'garden', 'floral']),
  _EmojiGroup('tree', '🌲', Color(0xFF4CAF50), <String>['tree', 'trees', 'forest', 'forests', 'woods', 'wood', 'pine', 'branch', 'branches', 'bark', 'roots', 'timber']),
  _EmojiGroup('leaf', '🍃', Color(0xFF81C784), <String>['leaf', 'leaves', 'green', 'grass', 'plant', 'plants', 'vine', 'jungle', 'grow', 'growing']),
  _EmojiGroup('earth', '🌍', Color(0xFF29B6F6), <String>['earth', 'world', 'globe', 'planet', 'land', 'ground', 'soil', 'worldwide']),
  _EmojiGroup('mountain', '🏔️', Color(0xFF90A4AE), <String>['mountain', 'mountains', 'hill', 'hills', 'peak', 'peaks', 'climb', 'climbing', 'valley', 'canyon']),
  _EmojiGroup('heart', '❤️', Color(0xFFFF1744), <String>['heart', 'hearts', 'heartbeat', 'love', 'lovers', 'lover', 'loving', 'loved', 'romance', 'romantic', 'crush', 'adore', 'passion', 'affection', 'sweet']),
  _EmojiGroup('broken_heart', '💔', Color(0xFFD50000), <String>['heartbreak', 'heartbroken', 'broken', 'breakup', 'cheater', 'betray', 'betrayed', 'pain', 'hurt', 'hurting', 'hurts', 'ache', 'aching', 'shatter', 'shattered']),
  _EmojiGroup('sparkling_heart', '❤️', Color(0xFFFF4081), <String>['beloved', 'darling', 'honey', 'sweetheart', 'precious', 'cherish', 'baby', 'babe']),
  _EmojiGroup('kiss', '💋', Color(0xFFF50057), <String>['kiss', 'kisses', 'kissing', 'kissed', 'lips', 'smooch', 'lipstick']),
  _EmojiGroup('hug', '🫂', Color(0xFFBA68C8), <String>['hug', 'hugs', 'embrace', 'holding', 'arms', 'reunited', 'comfort']),
  _EmojiGroup('baby', '👶', Color(0xFFFFB74D), <String>['babies', 'infant', 'child', 'kid', 'kids']),
  _EmojiGroup('angel', '👼', Color(0xFFFFF176), <String>['angel', 'angels', 'heaven', 'halo', 'saint', 'pure', 'blessed']),
  _EmojiGroup('friends', '🤝', Color(0xFFFFA726), <String>['friend', 'friends', 'brother', 'brothers', 'sister', 'sisters', 'crew', 'gang', 'squad', 'homie', 'homies', 'partner', 'team', 'trust']),
  _EmojiGroup('queen', '👸', Color(0xFFAB47BC), <String>['queen', 'queens', 'princess', 'lady', 'shawty', 'baddie', 'goddess']),
  _EmojiGroup('king', '👑', Color(0xFFFFD700), <String>['king', 'kings', 'prince', 'crown', 'royalty', 'royal', 'throne', 'lord', 'majesty']),
  _EmojiGroup('hand', '✋', Color(0xFFFFCC80), <String>['hand', 'hands', 'touch', 'touching', 'touched', 'reach', 'reaching', 'grab', 'palm', 'fingers']),
  _EmojiGroup('eyes', '👀', Color(0xFF40C4FF), <String>['eye', 'eyes', 'see', 'seeing', 'saw', 'seen', 'look', 'looking', 'looked', 'watch', 'watching', 'watched', 'stare', 'staring', 'vision', 'sight', 'gaze', 'glance', 'peek', 'blind']),
  _EmojiGroup('ear', '👂', Color(0xFFFFB74D), <String>['ear', 'ears', 'hear', 'hearing', 'heard', 'listen', 'listening', 'listened', 'whisper', 'whispering', 'echo', 'echoes', 'silence', 'silent']),
  _EmojiGroup('smile', '😊', Color(0xFFFFD600), <String>['smile', 'smiling', 'smiled', 'laugh', 'laughing', 'happy', 'joy', 'joyful', 'glad', 'cheerful', 'grin']),
  _EmojiGroup('crying', '😭', Color(0xFF29B6F6), <String>['cry', 'crying', 'cried', 'tear', 'tears', 'weep', 'weeping', 'wept', 'sob', 'sobbing', 'sad', 'sadness', 'sorrow', 'grief', 'lonely', 'loneliness', 'alone']),
  _EmojiGroup('blood', '🩸', Color(0xFFD50000), <String>['blood', 'bleed', 'bleeding', 'bled', 'wound', 'wounds']),
  _EmojiGroup('brain', '🧠', Color(0xFFF06292), <String>['mind', 'head', 'brain', 'think', 'thinking', 'thought', 'thoughts', 'wonder', 'wondering', 'idea']),
  _EmojiGroup('dream', '💭', Color(0xFFCE93D8), <String>['dream', 'dreams', 'dreaming', 'dreamt', 'wish', 'wishing', 'fantasy', 'illusion']),
  _EmojiGroup('sleep', '🛌', Color(0xFF9FA8DA), <String>['sleep', 'sleeping', 'slept', 'asleep', 'bed', 'pillow', 'slumber', 'tired', 'wake', 'waking']),
  _EmojiGroup('skull', '💀', Color(0xFFEEEEEE), <String>['dead', 'death', 'die', 'dying', 'died', 'skull', 'grave', 'tomb', 'cemetery', 'corpse', 'kill', 'killing', 'killed', 'murder', 'poison']),
  _EmojiGroup('ghost', '👻', Color(0xFFEDE7F6), <String>['ghost', 'ghosts', 'spirit', 'spirits', 'phantom', 'haunt', 'haunted', 'haunting', 'spooky']),
  _EmojiGroup('devil', '😈', Color(0xFF7B1FA2), <String>['devil', 'demon', 'demons', 'evil', 'hell', 'satan', 'sin', 'sins', 'wicked', 'monster']),
  _EmojiGroup('pray', '🙏', Color(0xFFFFD54F), <String>['pray', 'praying', 'prayer', 'prayers', 'bless', 'blessing', 'god', 'lord', 'faith', 'holy']),
  _EmojiGroup('mic', '🎤', Color(0xFFE040FB), <String>['sing', 'singing', 'sang', 'sung', 'song', 'songs', 'voice', 'voices', 'mic', 'microphone', 'vocal', 'vocals']),
  _EmojiGroup('music_notes', '🎵', Color(0xFF7C4DFF), <String>['music', 'melody', 'melodies', 'tune', 'tunes', 'note', 'notes', 'harmony', 'anthem', 'track', 'tracks']),
  _EmojiGroup('guitar', '🎸', Color(0xFFFF5252), <String>['guitar', 'guitars', 'strum', 'chords', 'riff', 'rock', 'rockstar']),
  _EmojiGroup('piano', '🎹', Color(0xFFEEEEEE), <String>['piano', 'keys', 'keyboard']),
  _EmojiGroup('drum', '🥁', Color(0xFFFF6E40), <String>['drum', 'drums', 'drummer', 'beat', 'beats', 'tempo', 'rhythm', 'percussion']),
  _EmojiGroup('headphones', '🎧', Color(0xFF40C4FF), <String>['headphones', 'headset', 'audio', 'soundtrack', 'playlist']),
  _EmojiGroup('speaker', '🔊', Color(0xFFFFAB00), <String>['loud', 'louder', 'speaker', 'speakers', 'sound', 'sounds', 'volume', 'bass', 'subwoofer', 'amp']),
  _EmojiGroup('radio', '📻', Color(0xFF8D6E63), <String>['radio', 'stereo', 'broadcast', 'frequency', 'station']),
  _EmojiGroup('disco', '🪩', Color(0xFFE0E0E0), <String>['dance', 'dancing', 'danced', 'dancer', 'dancers', 'groove', 'boogie', 'club', 'disco', 'nightclub', 'party', 'parties', 'floor', 'rave', 'weekend']),
  _EmojiGroup('celebrate', '🥂', Color(0xFFFFD600), <String>['celebrate', 'celebration', 'confetti', 'cheers', 'cheer', 'festival', 'champagne', 'toast']),
  _EmojiGroup('wine', '🍷', Color(0xFF880E4F), <String>['wine', 'redwine', 'merlot']),
  _EmojiGroup('beer', '🍺', Color(0xFFFFB300), <String>['beer', 'beers', 'ale', 'brew', 'pub', 'bar']),
  _EmojiGroup('cup_drink', '🥤', Color(0xFF26A69A), <String>['cup', 'cups', 'drink', 'drinks', 'drinking', 'drank', 'drunk', 'sip', 'sipping', 'pour', 'pouring', 'poured', 'henny', 'cocktail', 'liquor', 'alcohol', 'shot', 'shots', 'bottle', 'bottles', 'lean', 'sprite', 'doublecup']),
  _EmojiGroup('smoke', '🚬', Color(0xFFB0BEC5), <String>['smoke', 'smoking', 'cigarette', 'cigar', 'tobacco', 'weed', 'blunt', 'joint', 'vape']),
  _EmojiGroup('coffee', '☕', Color(0xFF795548), <String>['coffee', 'tea', 'cafe', 'espresso', 'mug', 'latte']),
  _EmojiGroup('pill', '💊', Color(0xFF00E676), <String>['pill', 'pills', 'meds', 'medicine', 'drug', 'drugs', 'dose', 'remedy']),
  _EmojiGroup('car', '🏎️', Color(0xFFFF1744), <String>['car', 'cars', 'auto', 'automobile', 'vehicle', 'truck', 'wheel', 'wheels', 'engine', 'drive', 'driving', 'drove', 'speed', 'speeding', 'fast', 'faster', 'race', 'racing', 'whip', 'ride', 'riding', 'lane', 'lanes', 'road', 'roads', 'street', 'streets', 'highway', 'freeway', 'avenue']),
  _EmojiGroup('plane', '✈️', Color(0xFF29B6F6), <String>['fly', 'flying', 'flew', 'flight', 'plane', 'airplane', 'jet', 'wings', 'wing', 'soar', 'skyhigh']),
  _EmojiGroup('rocket', '🚀', Color(0xFFFF3D00), <String>['rocket', 'blast', 'takeoff', 'launch', 'orbit', 'spaceship']),
  _EmojiGroup('ship', '🚢', Color(0xFF0288D1), <String>['ship', 'ships', 'boat', 'boats', 'sail', 'sailing', 'sailed', 'vessel', 'yacht', 'anchor', 'cruise']),
  _EmojiGroup('train', '🚆', Color(0xFF5C6BC0), <String>['train', 'trains', 'rail', 'railway', 'subway', 'locomotive', 'station']),
  _EmojiGroup('runner', '🏃', Color(0xFFFF9100), <String>['run', 'running', 'ran', 'runner', 'sprint', 'chase', 'chasing', 'rush', 'rushing', 'escape', 'flee']),
  _EmojiGroup('walker', '🚶', Color(0xFF78909C), <String>['walk', 'walking', 'walked', 'step', 'steps', 'pace', 'stride', 'footsteps', 'wander']),
  _EmojiGroup('city', '🏙️', Color(0xFF7E57C2), <String>['city', 'cities', 'town', 'towns', 'urban', 'skyline', 'downtown', 'metropolis', 'tower', 'towers']),
  _EmojiGroup('house', '🏠', Color(0xFFFFA726), <String>['home', 'house', 'houses', 'room', 'rooms', 'roof', 'door', 'doors', 'window', 'windows', 'mansion']),
  _EmojiGroup('castle', '🏰', Color(0xFFAB47BC), <String>['castle', 'palace', 'fortress', 'kingdom']),
  _EmojiGroup('beach', '🏖️', Color(0xFFFFE082), <String>['beach', 'sand', 'sandy', 'island', 'paradise', 'palm']),
  _EmojiGroup('hourglass', '⏳', Color(0xFFCE93D8), <String>['time', 'wait', 'waiting', 'waited', 'hour', 'hours', 'minute', 'minutes', 'second', 'seconds', 'clock', 'clocks', 'forever', 'eternity', 'always', 'never', 'late', 'later', 'delay', 'pause', 'slow', 'slows', 'slowly', 'soon', 'tick', 'ticking', 'tomorrow', 'yesterday']),
  _EmojiGroup('money', '💸', Color(0xFF00E676), <String>['money', 'cash', 'bands', 'dollar', 'dollars', 'bill', 'bills', 'pay', 'paying', 'paid', 'rich', 'wealth', 'wealthy', 'fortune', 'spend', 'spending', 'spent', 'currency', 'bag', 'bags']),
  _EmojiGroup('diamond', '💎', Color(0xFF00E5FF), <String>['diamond', 'diamonds', 'ice', 'icy', 'vvs', 'jewel', 'jewels', 'gem', 'gems', 'crystal', 'flawless']),
  _EmojiGroup('chains_ice', '⛓️', Color(0xFFCBD5E1), <String>['chain', 'chains', 'necklace', 'wrist', 'patek', 'rolex']),
  _EmojiGroup('gold', '👑', Color(0xFFFFD700), <String>['king', 'kings', 'queen', 'queens', 'crown', 'throne', 'gold', 'golden', 'royalty', 'royal', 'trophy', 'champion', 'winner', 'boss', 'legend']),
  _EmojiGroup('ring', '💍', Color(0xFF80DEEA), <String>['rings', 'wedding', 'marry', 'married', 'diamondring']),
  _EmojiGroup('sparkles', '✨', Color(0xFFFFD54F), <String>['sparkle', 'sparkles', 'glitter', 'magic', 'magical', 'flash', 'miracle', 'glow', 'glowing']),
  _EmojiGroup('phone', '📱', Color(0xFF42A5F5), <String>['phone', 'phones', 'call', 'calling', 'called', 'ring', 'ringing', 'cell', 'cellular', 'text', 'texting', 'message', 'messages', 'voicemail']),
  _EmojiGroup('message', '✉️', Color(0xFFFFA000), <String>['message', 'messages', 'text', 'texting', 'letter', 'letters', 'mail', 'note']),
  _EmojiGroup('book', '📖', Color(0xFFFF7043), <String>['book', 'books', 'story', 'stories', 'page', 'pages', 'read', 'reading', 'novel', 'chapter']),
  _EmojiGroup('write', '✍️', Color(0xFF26C6DA), <String>['write', 'writing', 'wrote', 'written', 'pen', 'pencil', 'word', 'words', 'rhyme', 'poem']),
  _EmojiGroup('camera', '📷', Color(0xFF78909C), <String>['camera', 'photo', 'photos', 'picture', 'pictures', 'snapshot', 'snap', 'pose', 'flash']),
  _EmojiGroup('lock', '🔒', Color(0xFF90A4AE), <String>['lock', 'locks', 'locked', 'trap', 'trapped', 'cage', 'secret', 'secrets']),
  _EmojiGroup('key', '🔑', Color(0xFFFFD54F), <String>['key', 'keys', 'unlock', 'unlocked', 'clue', 'solution']),
  _EmojiGroup('bomb', '💣', Color(0xFF424242), <String>['bomb', 'bombs', 'explode', 'explosion', 'boom', 'blast', 'dynamite']),
  _EmojiGroup('firework', '🎆', Color(0xFFFF4081), <String>['firework', 'fireworks', 'celebrate']),
  _EmojiGroup('love_hands', '❤️', Color(0xFFF472B6), <String>['babe', 'hold', 'holding', 'embrace', 'mine', 'yours', 'belong', 'together']),
  _EmojiGroup('wilt_heartache', '🥀', Color(0xFFFB7185), <String>['fade', 'faded', 'fading', 'wither', 'regret', 'sorry', 'goodbye', 'bye', 'gone', 'lost', 'empty', 'numb', 'scar', 'scars']),
  _EmojiGroup('hype_lit', '🔥', Color(0xFFFB923C), <String>['lit', 'fever', 'heat', 'crazy', 'wild', 'savage', 'iconic', 'unreal', 'insane', 'alive', 'tonight']),
  _EmojiGroup('shades_style', '🕶️', Color(0xFF94A3B8), <String>['shade', 'shades', 'sunglasses', 'switch', 'tinted', 'cool', 'stunt', 'flex']),
  _EmojiGroup('mask_drama', '🎭', Color(0xFFC084FC), <String>['lie', 'lies', 'lying', 'lied', 'fake', 'mask', 'masks', 'pretend', 'acting', 'drama', 'twofaced', 'rumor', 'truth']),
  _EmojiGroup('cosmic_dizzy', '💭', Color(0xFFC084FC), <String>['dream', 'dreams', 'dreaming', 'dreamt', 'float', 'floating', 'dizzy', 'aura', 'thoughts', 'mind', 'imagine']),
  _EmojiGroup('eyes_secret', '👀', Color(0xFFA78BFA), <String>['eyes', 'eye', 'look', 'looking', 'stare', 'staring', 'watch', 'watching', 'see', 'seeing', 'seen', 'hide', 'hiding', 'whisper', 'blind']),
  _EmojiGroup('rain_weather', '🌧️', Color(0xFF38BDF8), <String>['rain', 'raining', 'rainy', 'storm', 'storms', 'stormy', 'pouring', 'drizzle', 'wet', 'thunderstorm']),
  _EmojiGroup('butterfly_freedom', '🦋', Color(0xFF34D399), <String>['fly', 'flying', 'flew', 'wings', 'wing', 'free', 'freedom', 'butterfly', 'butterflies', 'escape', 'soar', 'soaring', 'high', 'higher']),
  _EmojiGroup('black_heart', '🖤', Color(0xFF94A3B8), <String>['dark', 'darkness', 'black', 'shadow', 'shadows', 'midnight', 'demon', 'demons', 'sin', 'void', 'velvet']),
  _EmojiGroup('music_groove', '🎵', Color(0xFFF43F5E), <String>['music', 'song', 'songs', 'sing', 'singing', 'sang', 'beat', 'beats', 'rhythm', 'melody', 'chorus', 'radio', 'stereo', 'bass', 'vibe', 'vibes', 'tune']),
];

final Map<String, EmojiMatch> _lookup = _buildLookup();

Map<String, EmojiMatch> _buildLookup() {
  final map = <String, EmojiMatch>{};
  for (final group in _groups) {
    final match = EmojiMatch(
      id: group.id,
      emoji: group.emoji,
      accentColor: group.accentColor,
    );
    for (final w in group.words) {
      map.putIfAbsent(w, () => match);
    }
  }
  return Map<String, EmojiMatch>.unmodifiable(map);
}

/// Matches spoken lyric words against Desktop's full contextual emoji lexicon
/// with morphological inflection stemming (-es, -s, -ing, -ed, -ies).
abstract final class EmojiMatcher {
  static String normalizeWord(String raw) {
    return raw
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'^[^a-z0-9]+|[^a-z0-9]+$'), '');
  }

  static EmojiMatch? matchWord(String raw, {bool enabled = true}) {
    if (!enabled) return null;
    final word = normalizeWord(raw);
    if (word.length < 2) return null;

    // 1. Direct exact lookup
    final direct = _lookup[word];
    if (direct != null) return direct;

    // 2. Plural / 3rd-person singular (-es, -s)
    if (word.endsWith('es') && word.length > 4) {
      final m = _lookup[word.substring(0, word.length - 2)];
      if (m != null) return m;
    }
    if (word.endsWith('s') && word.length > 3) {
      final m = _lookup[word.substring(0, word.length - 1)];
      if (m != null) return m;
    }

    // 3. Verb participles: -ing (including doubled consonant & silent e)
    if (word.endsWith('ing') && word.length > 5) {
      final stem = word.substring(0, word.length - 3);
      final m = _lookup[stem];
      if (m != null) return m;
      if (stem.length >= 3 && stem[stem.length - 1] == stem[stem.length - 2]) {
        final deDoubled = _lookup[stem.substring(0, stem.length - 1)];
        if (deDoubled != null) return deDoubled;
      }
      final withE = _lookup['${stem}e'];
      if (withE != null) return withE;
    }

    // 4. Past tense: -ed (including doubled consonant & silent e)
    if (word.endsWith('ed') && word.length > 4) {
      final stem = word.substring(0, word.length - 2);
      final m = _lookup[stem];
      if (m != null) return m;
      if (stem.length >= 3 && stem[stem.length - 1] == stem[stem.length - 2]) {
        final deDoubled = _lookup[stem.substring(0, stem.length - 1)];
        if (deDoubled != null) return deDoubled;
      }
      final withE = _lookup['${stem}e'];
      if (withE != null) return withE;
    }

    // 5. -ies -> -y (e.g. memories -> memory)
    if (word.endsWith('ies') && word.length > 4) {
      final m = _lookup['${word.substring(0, word.length - 3)}y'];
      if (m != null) return m;
    }

    return null;
  }

  /// Picks up to [maxCount] distinct contextual emoji matches anchored to
  /// word indices in [words] (matching Desktop's NativeDesign inline rhythm).
  static Map<int, EmojiMatch> pickInlineWordEmojis(
    List<String> words, {
    bool enabled = true,
    int maxCount = 2,
  }) {
    if (!enabled || words.isEmpty || maxCount <= 0) {
      return const <int, EmojiMatch>{};
    }
    final result = <int, EmojiMatch>{};
    final usedIds = <String>{};
    for (var i = 0; i < words.length; i++) {
      final m = matchWord(words[i], enabled: enabled);
      if (m == null || usedIds.contains(m.id)) continue;
      usedIds.add(m.id);
      result[i] = m;
      if (result.length >= maxCount) break;
    }
    return result;
  }
}
