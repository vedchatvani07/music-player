import React from 'react';
import { WordIconMatch } from './types';

interface EmojiGroup {
  id: string;
  emoji: string;
  accentColor: string;
  words: string[];
}

const EMOJI_GROUPS: EmojiGroup[] = [
  // ── 1. Nature & Sky ──────────────────────────────────────────────────────────
  {
    id: 'fire',
    emoji: '🔥',
    accentColor: '#FF5722',
    words: [
      'fire', 'flame', 'flames', 'blaze', 'blazing', 'burn', 'burning', 'burned', 'burnt',
      'spark', 'sparks', 'ember', 'embers', 'inferno', 'ash', 'ashes', 'smoke', 'hot',
      'heat', 'ignite', 'match', 'wildfire'
    ],
  },
  {
    id: 'ocean',
    emoji: '🌊',
    accentColor: '#00B0FF',
    words: [
      'water', 'ocean', 'oceans', 'sea', 'seas', 'river', 'rivers', 'stream', 'lake',
      'lakes', 'wave', 'waves', 'tide', 'tides', 'flow', 'flowing', 'drown', 'drowning',
      'splash', 'current', 'deep', 'depths', 'coast', 'shore', 'tsunami'
    ],
  },
  {
    id: 'rain',
    emoji: '🌧️',
    accentColor: '#4FC3F7',
    words: [
      'rain', 'raining', 'rainy', 'drop', 'drops', 'teardrop', 'teardrops', 'pour',
      'pouring', 'poured', 'drip', 'dripping', 'wet', 'shower', 'showers', 'downpour'
    ],
  },
  {
    id: 'sun',
    emoji: '☀️',
    accentColor: '#FFD600',
    words: [
      'sun', 'sunny', 'sunshine', 'daylight', 'day', 'days', 'dawn', 'sunrise',
      'sunset', 'bright', 'summer', 'noon', 'midday', 'solar', 'ray', 'rays', 'beam'
    ],
  },
  {
    id: 'moon',
    emoji: '🌙',
    accentColor: '#FFF59D',
    words: [
      'moon', 'moons', 'midnight', 'night', 'nights', 'nighttime', 'lunar', 'crescent',
      'dark', 'darkness', 'evening', 'dusk', 'twilight', 'shadow', 'shadows'
    ],
  },
  {
    id: 'star',
    emoji: '⭐',
    accentColor: '#FFEB3B',
    words: [
      'star', 'stars', 'starboy', 'superstar', 'galaxy', 'space', 'universe', 'cosmos',
      'starlight', 'astronomy', 'planet', 'planets', 'shining'
    ],
  },
  {
    id: 'cloud',
    emoji: '☁️',
    accentColor: '#B0BEC5',
    words: [
      'cloud', 'clouds', 'cloudy', 'sky', 'skies', 'fog', 'foggy', 'mist', 'misty', 'haze',
      'overcast', 'grey', 'gray', 'vapor', 'skyline', 'air'
    ],
  },
  {
    id: 'snow',
    emoji: '❄️',
    accentColor: '#81D4FA',
    words: [
      'snow', 'snowing', 'snowy', 'cold', 'colder', 'coldest',
      'freeze', 'freezing', 'frozen', 'winter', 'frost', 'frosty', 'chill', 'chilly',
      'polar', 'glacier', 'blizzard'
    ],
  },
  {
    id: 'wind',
    emoji: '💨',
    accentColor: '#CFD8DC',
    words: [
      'wind', 'windy', 'breeze', 'air', 'gust', 'blow', 'blowing', 'blown',
      'breath', 'breathe', 'breathing', 'tornado', 'hurricane', 'cyclone'
    ],
  },
  {
    id: 'lightning',
    emoji: '⚡',
    accentColor: '#FFEA00',
    words: [
      'lightning', 'thunder', 'thunderstorm', 'bolt', 'electric', 'electricity',
      'shock', 'energy', 'voltage', 'power', 'flash', 'strike'
    ],
  },
  {
    id: 'rose',
    emoji: '🌹',
    accentColor: '#E91E63',
    words: ['rose', 'roses', 'thorn', 'thorns', 'redrose'],
  },
  {
    id: 'flower',
    emoji: '🌸',
    accentColor: '#F48FB1',
    words: [
      'flower', 'flowers', 'bloom', 'blooming', 'bloomed', 'blossom', 'blossoms',
      'petal', 'petals', 'spring', 'violet', 'poppy', 'garden', 'floral'
    ],
  },
  {
    id: 'tree',
    emoji: '🌲',
    accentColor: '#4CAF50',
    words: [
      'tree', 'trees', 'forest', 'forests', 'woods', 'wood', 'pine', 'branch',
      'branches', 'bark', 'roots', 'timber'
    ],
  },
  {
    id: 'leaf',
    emoji: '🍃',
    accentColor: '#81C784',
    words: ['leaf', 'leaves', 'green', 'grass', 'plant', 'plants', 'vine', 'jungle', 'grow', 'growing'],
  },
  {
    id: 'earth',
    emoji: '🌍',
    accentColor: '#29B6F6',
    words: ['earth', 'world', 'globe', 'planet', 'land', 'ground', 'soil', 'worldwide'],
  },
  {
    id: 'mountain',
    emoji: '🏔️',
    accentColor: '#90A4AE',
    words: ['mountain', 'mountains', 'hill', 'hills', 'peak', 'peaks', 'climb', 'climbing', 'valley', 'canyon'],
  },

  // ── 2. Connection, People & Romance ──────────────────────────────────────────
  {
    id: 'heart',
    emoji: '❤️',
    accentColor: '#FF1744',
    words: [
      'heart', 'hearts', 'heartbeat', 'love', 'lovers', 'lover', 'loving', 'loved',
      'romance', 'romantic', 'crush', 'adore', 'passion', 'affection', 'sweet'
    ],
  },
  {
    id: 'broken_heart',
    emoji: '💔',
    accentColor: '#D50000',
    words: [
      'heartbreak', 'heartbroken', 'broken', 'breakup', 'cheater', 'betray', 'betrayed',
      'pain', 'hurt', 'hurting', 'hurts', 'ache', 'aching', 'shatter', 'shattered'
    ],
  },
  {
    id: 'sparkling_heart',
    emoji: '❤️',
    accentColor: '#FF4081',
    words: ['beloved', 'darling', 'honey', 'sweetheart', 'precious', 'cherish', 'baby', 'babe'],
  },
  {
    id: 'kiss',
    emoji: '💋',
    accentColor: '#F50057',
    words: ['kiss', 'kisses', 'kissing', 'kissed', 'lips', 'smooch', 'lipstick'],
  },
  {
    id: 'hug',
    emoji: '🫂',
    accentColor: '#BA68C8',
    words: ['hug', 'hugs', 'embrace', 'holding', 'arms', 'reunited', 'comfort'],
  },
  {
    id: 'baby',
    emoji: '👶',
    accentColor: '#FFB74D',
    words: ['babies', 'infant', 'child', 'kid', 'kids'],
  },
  {
    id: 'angel',
    emoji: '👼',
    accentColor: '#FFF176',
    words: ['angel', 'angels', 'heaven', 'halo', 'saint', 'pure', 'blessed'],
  },
  {
    id: 'friends',
    emoji: '🤝',
    accentColor: '#FFA726',
    words: [
      'friend', 'friends', 'brother', 'brothers', 'sister', 'sisters', 'crew',
      'gang', 'squad', 'homie', 'homies', 'partner', 'team', 'trust'
    ],
  },
  {
    id: 'queen',
    emoji: '👸',
    accentColor: '#AB47BC',
    words: ['queen', 'queens', 'princess', 'lady', 'shawty', 'baddie', 'goddess'],
  },
  {
    id: 'king',
    emoji: '👑',
    accentColor: '#FFD700',
    words: ['king', 'kings', 'prince', 'crown', 'royalty', 'royal', 'throne', 'lord', 'majesty'],
  },
  {
    id: 'hand',
    emoji: '✋',
    accentColor: '#FFCC80',
    words: ['hand', 'hands', 'touch', 'touching', 'touched', 'reach', 'reaching', 'grab', 'palm', 'fingers'],
  },

  // ── 3. Feelings, Senses & Mind ───────────────────────────────────────────────
  {
    id: 'eyes',
    emoji: '👀',
    accentColor: '#40C4FF',
    words: [
      'eye', 'eyes', 'see', 'seeing', 'saw', 'seen', 'look', 'looking', 'looked',
      'watch', 'watching', 'watched', 'stare', 'staring', 'vision', 'sight', 'gaze',
      'glance', 'peek', 'blind'
    ],
  },
  {
    id: 'ear',
    emoji: '👂',
    accentColor: '#FFB74D',
    words: [
      'ear', 'ears', 'hear', 'hearing', 'heard', 'listen', 'listening', 'listened',
      'whisper', 'whispering', 'echo', 'echoes', 'silence', 'silent'
    ],
  },
  {
    id: 'smile',
    emoji: '😊',
    accentColor: '#FFD600',
    words: ['smile', 'smiling', 'smiled', 'laugh', 'laughing', 'happy', 'joy', 'joyful', 'glad', 'cheerful', 'grin'],
  },
  {
    id: 'crying',
    emoji: '😭',
    accentColor: '#29B6F6',
    words: [
      'cry', 'crying', 'cried', 'tear', 'tears', 'weep', 'weeping', 'wept',
      'sob', 'sobbing', 'sad', 'sadness', 'sorrow', 'grief', 'lonely', 'loneliness', 'alone'
    ],
  },
  {
    id: 'blood',
    emoji: '🩸',
    accentColor: '#D50000',
    words: ['blood', 'bleed', 'bleeding', 'bled', 'wound', 'wounds'],
  },
  {
    id: 'brain',
    emoji: '🧠',
    accentColor: '#F06292',
    words: ['mind', 'head', 'brain', 'think', 'thinking', 'thought', 'thoughts', 'wonder', 'wondering', 'idea'],
  },
  {
    id: 'dream',
    emoji: '💭',
    accentColor: '#CE93D8',
    words: ['dream', 'dreams', 'dreaming', 'dreamt', 'wish', 'wishing', 'fantasy', 'illusion'],
  },
  {
    id: 'sleep',
    emoji: '🛌',
    accentColor: '#9FA8DA',
    words: ['sleep', 'sleeping', 'slept', 'asleep', 'bed', 'pillow', 'slumber', 'tired', 'wake', 'waking'],
  },
  {
    id: 'skull',
    emoji: '💀',
    accentColor: '#EEEEEE',
    words: [
      'dead', 'death', 'die', 'dying', 'died', 'skull', 'grave', 'tomb', 'cemetery',
      'corpse', 'kill', 'killing', 'killed', 'murder', 'poison'
    ],
  },
  {
    id: 'ghost',
    emoji: '👻',
    accentColor: '#EDE7F6',
    words: ['ghost', 'ghosts', 'spirit', 'spirits', 'phantom', 'haunt', 'haunted', 'haunting', 'spooky'],
  },
  {
    id: 'devil',
    emoji: '😈',
    accentColor: '#7B1FA2',
    words: ['devil', 'demon', 'demons', 'evil', 'hell', 'satan', 'sin', 'sins', 'wicked', 'monster'],
  },
  {
    id: 'pray',
    emoji: '🙏',
    accentColor: '#FFD54F',
    words: ['pray', 'praying', 'prayer', 'prayers', 'bless', 'blessing', 'god', 'lord', 'faith', 'holy'],
  },

  // ── 4. Music, Nightlife & Sound ──────────────────────────────────────────────
  {
    id: 'mic',
    emoji: '🎤',
    accentColor: '#E040FB',
    words: ['sing', 'singing', 'sang', 'sung', 'song', 'songs', 'voice', 'voices', 'mic', 'microphone', 'vocal', 'vocals'],
  },
  {
    id: 'music_notes',
    emoji: '🎵',
    accentColor: '#7C4DFF',
    words: ['music', 'melody', 'melodies', 'tune', 'tunes', 'note', 'notes', 'harmony', 'anthem', 'track', 'tracks'],
  },
  {
    id: 'guitar',
    emoji: '🎸',
    accentColor: '#FF5252',
    words: ['guitar', 'guitars', 'strum', 'chords', 'riff', 'rock', 'rockstar'],
  },
  {
    id: 'piano',
    emoji: '🎹',
    accentColor: '#EEEEEE',
    words: ['piano', 'keys', 'keyboard'],
  },
  {
    id: 'drum',
    emoji: '🥁',
    accentColor: '#FF6E40',
    words: ['drum', 'drums', 'drummer', 'beat', 'beats', 'tempo', 'rhythm', 'percussion'],
  },
  {
    id: 'headphones',
    emoji: '🎧',
    accentColor: '#40C4FF',
    words: ['headphones', 'headset', 'audio', 'soundtrack', 'playlist'],
  },
  {
    id: 'speaker',
    emoji: '🔊',
    accentColor: '#FFAB00',
    words: ['loud', 'louder', 'speaker', 'speakers', 'sound', 'sounds', 'volume', 'bass', 'subwoofer', 'amp'],
  },
  {
    id: 'radio',
    emoji: '📻',
    accentColor: '#8D6E63',
    words: ['radio', 'stereo', 'broadcast', 'frequency', 'station'],
  },
  {
    id: 'disco',
    emoji: '🪩',
    accentColor: '#E0E0E0',
    words: [
      'dance', 'dancing', 'danced', 'dancer', 'dancers', 'groove', 'boogie',
      'club', 'disco', 'nightclub', 'party', 'parties', 'floor', 'rave', 'weekend'
    ],
  },
  {
    id: 'celebrate',
    emoji: '🥂',
    accentColor: '#FFD600',
    words: ['celebrate', 'celebration', 'confetti', 'cheers', 'cheer', 'festival', 'champagne', 'toast'],
  },
  {
    id: 'wine',
    emoji: '🍷',
    accentColor: '#880E4F',
    words: ['wine', 'redwine', 'merlot'],
  },
  {
    id: 'beer',
    emoji: '🍺',
    accentColor: '#FFB300',
    words: ['beer', 'beers', 'ale', 'brew', 'pub', 'bar'],
  },
  {
    id: 'cup_drink',
    emoji: '🥤',
    accentColor: '#26A69A',
    words: [
      'cup', 'cups', 'drink', 'drinks', 'drinking', 'drank', 'drunk', 'sip', 'sipping',
      'pour', 'pouring', 'poured', 'henny', 'cocktail', 'liquor', 'alcohol',
      'shot', 'shots', 'bottle', 'bottles', 'lean', 'sprite', 'doublecup'
    ],
  },
  {
    id: 'smoke',
    emoji: '🚬',
    accentColor: '#B0BEC5',
    words: ['smoke', 'smoking', 'cigarette', 'cigar', 'tobacco', 'weed', 'blunt', 'joint', 'vape'],
  },
  {
    id: 'coffee',
    emoji: '☕',
    accentColor: '#795548',
    words: ['coffee', 'tea', 'cafe', 'espresso', 'mug', 'latte'],
  },
  {
    id: 'pill',
    emoji: '💊',
    accentColor: '#00E676',
    words: ['pill', 'pills', 'meds', 'medicine', 'drug', 'drugs', 'dose', 'remedy'],
  },

  // ── 5. Motion, Travel & Places ───────────────────────────────────────────────
  {
    id: 'car',
    emoji: '🏎️',
    accentColor: '#FF1744',
    words: [
      'car', 'cars', 'auto', 'automobile', 'vehicle', 'truck', 'wheel', 'wheels', 'engine',
      'drive', 'driving', 'drove', 'speed', 'speeding', 'fast', 'faster', 'race', 'racing',
      'whip', 'ride', 'riding', 'lane', 'lanes', 'road', 'roads', 'street', 'streets',
      'highway', 'freeway', 'avenue'
    ],
  },
  {
    id: 'plane',
    emoji: '✈️',
    accentColor: '#29B6F6',
    words: ['fly', 'flying', 'flew', 'flight', 'plane', 'airplane', 'jet', 'wings', 'wing', 'soar', 'skyhigh'],
  },
  {
    id: 'rocket',
    emoji: '🚀',
    accentColor: '#FF3D00',
    words: ['rocket', 'blast', 'takeoff', 'launch', 'orbit', 'spaceship'],
  },
  {
    id: 'ship',
    emoji: '🚢',
    accentColor: '#0288D1',
    words: ['ship', 'ships', 'boat', 'boats', 'sail', 'sailing', 'sailed', 'vessel', 'yacht', 'anchor', 'cruise'],
  },
  {
    id: 'train',
    emoji: '🚆',
    accentColor: '#5C6BC0',
    words: ['train', 'trains', 'rail', 'railway', 'subway', 'locomotive', 'station'],
  },
  {
    id: 'runner',
    emoji: '🏃',
    accentColor: '#FF9100',
    words: ['run', 'running', 'ran', 'runner', 'sprint', 'chase', 'chasing', 'rush', 'rushing', 'escape', 'flee'],
  },
  {
    id: 'walker',
    emoji: '🚶',
    accentColor: '#78909C',
    words: ['walk', 'walking', 'walked', 'step', 'steps', 'pace', 'stride', 'footsteps', 'wander'],
  },
  {
    id: 'city',
    emoji: '🏙️',
    accentColor: '#7E57C2',
    words: ['city', 'cities', 'town', 'towns', 'urban', 'skyline', 'downtown', 'metropolis', 'tower', 'towers'],
  },
  {
    id: 'house',
    emoji: '🏠',
    accentColor: '#FFA726',
    words: ['home', 'house', 'houses', 'room', 'rooms', 'roof', 'door', 'doors', 'window', 'windows', 'mansion'],
  },
  {
    id: 'castle',
    emoji: '🏰',
    accentColor: '#AB47BC',
    words: ['castle', 'palace', 'fortress', 'kingdom'],
  },
  {
    id: 'beach',
    emoji: '🏖️',
    accentColor: '#FFE082',
    words: ['beach', 'sand', 'sandy', 'island', 'paradise', 'palm'],
  },

  // ── 6. Time, Money & Luxury ──────────────────────────────────────────────────
  {
    id: 'hourglass',
    emoji: '⏳',
    accentColor: '#CE93D8',
    words: [
      'time', 'wait', 'waiting', 'waited', 'hour', 'hours', 'minute', 'minutes',
      'second', 'seconds', 'clock', 'clocks', 'forever', 'eternity', 'always',
      'never', 'late', 'later', 'delay', 'pause', 'slow', 'slows', 'slowly',
      'soon', 'tick', 'ticking', 'tomorrow', 'yesterday'
    ],
  },
  {
    id: 'money',
    emoji: '💸',
    accentColor: '#00E676',
    words: [
      'money', 'cash', 'bands', 'dollar', 'dollars', 'bill', 'bills', 'pay', 'paying', 'paid',
      'rich', 'wealth', 'wealthy', 'fortune', 'spend', 'spending', 'spent', 'currency', 'bag', 'bags'
    ],
  },
  {
    id: 'diamond',
    emoji: '💎',
    accentColor: '#00E5FF',
    words: ['diamond', 'diamonds', 'ice', 'icy', 'vvs', 'jewel', 'jewels', 'gem', 'gems', 'crystal', 'flawless'],
  },
  {
    id: 'chains_ice',
    emoji: '⛓️',
    accentColor: '#CBD5E1',
    words: ['chain', 'chains', 'necklace', 'wrist', 'patek', 'rolex'],
  },
  {
    id: 'gold',
    emoji: '👑',
    accentColor: '#FFD700',
    words: ['king', 'kings', 'queen', 'queens', 'crown', 'throne', 'gold', 'golden', 'royalty', 'royal', 'trophy', 'champion', 'winner', 'boss', 'legend'],
  },
  {
    id: 'ring',
    emoji: '💍',
    accentColor: '#80DEEA',
    words: ['rings', 'wedding', 'marry', 'married', 'diamondring'],
  },
  {
    id: 'sparkles',
    emoji: '✨',
    accentColor: '#FFD54F',
    words: ['sparkle', 'sparkles', 'glitter', 'magic', 'magical', 'flash', 'miracle', 'glow', 'glowing'],
  },

  // ── 7. Everyday Objects & Communication ──────────────────────────────────────
  {
    id: 'phone',
    emoji: '📱',
    accentColor: '#42A5F5',
    words: ['phone', 'phones', 'call', 'calling', 'called', 'ring', 'ringing', 'cell', 'cellular', 'text', 'texting', 'message', 'messages', 'voicemail'],
  },
  {
    id: 'message',
    emoji: '✉️',
    accentColor: '#FFA000',
    words: ['message', 'messages', 'text', 'texting', 'letter', 'letters', 'mail', 'note'],
  },
  {
    id: 'book',
    emoji: '📖',
    accentColor: '#FF7043',
    words: ['book', 'books', 'story', 'stories', 'page', 'pages', 'read', 'reading', 'novel', 'chapter'],
  },
  {
    id: 'write',
    emoji: '✍️',
    accentColor: '#26C6DA',
    words: ['write', 'writing', 'wrote', 'written', 'pen', 'pencil', 'word', 'words', 'rhyme', 'poem'],
  },
  {
    id: 'camera',
    emoji: '📷',
    accentColor: '#78909C',
    words: ['camera', 'photo', 'photos', 'picture', 'pictures', 'snapshot', 'snap', 'pose', 'flash'],
  },
  {
    id: 'lock',
    emoji: '🔒',
    accentColor: '#90A4AE',
    words: ['lock', 'locks', 'locked', 'trap', 'trapped', 'cage', 'secret', 'secrets'],
  },
  {
    id: 'key',
    emoji: '🔑',
    accentColor: '#FFD54F',
    words: ['key', 'keys', 'unlock', 'unlocked', 'clue', 'solution'],
  },
  {
    id: 'bomb',
    emoji: '💣',
    accentColor: '#424242',
    words: ['bomb', 'bombs', 'explode', 'explosion', 'boom', 'blast', 'dynamite'],
  },
  {
    id: 'firework',
    emoji: '🎆',
    accentColor: '#FF4081',
    words: ['firework', 'fireworks', 'celebrate'],
  },

  // ── Expressive Mood & Lyrical Vocabulary Expansion ────────────────────────────
  {
    id: 'love_hands',
    emoji: '❤️',
    accentColor: '#F472B6',
    words: ['babe', 'hold', 'holding', 'embrace', 'mine', 'yours', 'belong', 'together'],
  },
  {
    id: 'wilt_heartache',
    emoji: '🥀',
    accentColor: '#FB7185',
    words: ['fade', 'faded', 'fading', 'wither', 'regret', 'sorry', 'goodbye', 'bye', 'gone', 'lost', 'empty', 'numb', 'scar', 'scars'],
  },
  {
    id: 'hype_lit',
    emoji: '🔥',
    accentColor: '#FB923C',
    words: ['lit', 'fever', 'heat', 'crazy', 'wild', 'savage', 'iconic', 'unreal', 'insane', 'alive', 'tonight'],
  },
  {
    id: 'shades_style',
    emoji: '🕶️',
    accentColor: '#94A3B8',
    words: ['shade', 'shades', 'sunglasses', 'switch', 'tinted', 'cool', 'stunt', 'flex'],
  },
  {
    id: 'mask_drama',
    emoji: '🎭',
    accentColor: '#C084FC',
    words: ['lie', 'lies', 'lying', 'lied', 'fake', 'mask', 'masks', 'pretend', 'acting', 'drama', 'twofaced', 'rumor', 'truth'],
  },
  {
    id: 'cosmic_dizzy',
    emoji: '💭',
    accentColor: '#C084FC',
    words: ['dream', 'dreams', 'dreaming', 'dreamt', 'float', 'floating', 'dizzy', 'aura', 'thoughts', 'mind', 'imagine'],
  },
  {
    id: 'eyes_secret',
    emoji: '👀',
    accentColor: '#A78BFA',
    words: ['eyes', 'eye', 'look', 'looking', 'stare', 'staring', 'watch', 'watching', 'see', 'seeing', 'seen', 'hide', 'hiding', 'whisper', 'blind'],
  },
  {
    id: 'rain_weather',
    emoji: '🌧️',
    accentColor: '#38BDF8',
    words: ['rain', 'raining', 'rainy', 'storm', 'storms', 'stormy', 'pouring', 'drizzle', 'wet', 'thunderstorm'],
  },
  {
    id: 'butterfly_freedom',
    emoji: '🦋',
    accentColor: '#34D399',
    words: ['fly', 'flying', 'flew', 'wings', 'wing', 'free', 'freedom', 'butterfly', 'butterflies', 'escape', 'soar', 'soaring', 'high', 'higher'],
  },
  {
    id: 'black_heart',
    emoji: '🖤',
    accentColor: '#94A3B8',
    words: ['dark', 'darkness', 'black', 'shadow', 'shadows', 'midnight', 'demon', 'demons', 'sin', 'void', 'velvet'],
  },
  {
    id: 'music_groove',
    emoji: '🎵',
    accentColor: '#F43F5E',
    words: ['music', 'song', 'songs', 'sing', 'singing', 'sang', 'beat', 'beats', 'rhythm', 'melody', 'chorus', 'radio', 'stereo', 'bass', 'vibe', 'vibes', 'tune'],
  },
];

// Reusable wrapper component rendering full-color emoji with clean drop-shadow
const createEmojiIcon = (emoji: string): React.FC<{ className?: string; style?: React.CSSProperties }> => {
  const EmojiRenderer: React.FC<{ className?: string; style?: React.CSSProperties }> = ({ className, style }) => {
    return React.createElement(
      'span',
      {
        className: `inline-flex items-center justify-center select-none leading-none ${className || ''}`,
        style: {
          filter: 'drop-shadow(0 2px 4px rgba(0, 0, 0, 0.45))',
          ...style,
        },
      },
      emoji
    );
  };
  EmojiRenderer.displayName = `EmojiIcon_${emoji}`;
  return EmojiRenderer;
};

// Build fast O(1) dictionary map
const EMOJI_WORD_MAP = new Map<string, WordIconMatch>();

for (const group of EMOJI_GROUPS) {
  const match: WordIconMatch = {
    id: group.id,
    emoji: group.emoji,
    accentColor: group.accentColor,
    icon: createEmojiIcon(group.emoji),
  };
  for (const w of group.words) {
    EMOJI_WORD_MAP.set(w.toLowerCase(), match);
  }
}

/**
 * Total unique mapped keywords in the dictionary (450+ keywords)
 */
export const TOTAL_MAPPED_WORDS_COUNT = EMOJI_WORD_MAP.size;

/**
 * Normalizes input text into a clean alphanumeric lowercase token
 */
function cleanLookupWord(word: string): string {
  return word
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]/gu, '')
    .trim();
}

/**
 * Returns a matched emoji icon + accent color for a word, or null if no match.
 * Performs fast O(1) exact lookup, followed by stem/inflection fallback (s, es, ing, ed, y -> ies).
 */
export function matchWordIcon(rawWord: string): WordIconMatch | null {
  if (!rawWord || rawWord.length < 2) return null;
  const word = cleanLookupWord(rawWord);
  if (!word || word.length < 2) return null;

  // 1. Direct match
  const direct = EMOJI_WORD_MAP.get(word);
  if (direct) return direct;

  // 2. Inflection fallback: plural -s / -es
  if (word.endsWith('es') && word.length > 4) {
    const stem = word.slice(0, -2);
    const m = EMOJI_WORD_MAP.get(stem);
    if (m) return m;
  }
  if (word.endsWith('s') && word.length > 3) {
    const stem = word.slice(0, -1);
    const m = EMOJI_WORD_MAP.get(stem);
    if (m) return m;
  }

  // 3. Verb participles: -ing (with doubled consonant handling e.g. running -> run, swimming -> swim)
  if (word.endsWith('ing') && word.length > 5) {
    const stem = word.slice(0, -3);
    const m = EMOJI_WORD_MAP.get(stem);
    if (m) return m;

    // Handle doubled consonant e.g. runn -> run, dropp -> drop
    if (stem.length >= 3 && stem[stem.length - 1] === stem[stem.length - 2]) {
      const deDoubled = stem.slice(0, -1);
      const mDouble = EMOJI_WORD_MAP.get(deDoubled);
      if (mDouble) return mDouble;
    }

    // Handle dropped silent e e.g. dancing -> dance, smiling -> smile
    const withE = stem + 'e';
    const mE = EMOJI_WORD_MAP.get(withE);
    if (mE) return mE;
  }

  // 4. Past tense: -ed
  if (word.endsWith('ed') && word.length > 4) {
    const stem = word.slice(0, -2);
    const m = EMOJI_WORD_MAP.get(stem);
    if (m) return m;

    if (stem.length >= 3 && stem[stem.length - 1] === stem[stem.length - 2]) {
      const deDoubled = stem.slice(0, -1);
      const mDouble = EMOJI_WORD_MAP.get(deDoubled);
      if (mDouble) return mDouble;
    }

    const withE = stem + 'e';
    const mE = EMOJI_WORD_MAP.get(withE);
    if (mE) return mE;
  }

  // 5. -ies to -y (e.g. memories -> memory)
  if (word.endsWith('ies') && word.length > 4) {
    const stem = word.slice(0, -3) + 'y';
    const m = EMOJI_WORD_MAP.get(stem);
    if (m) return m;
  }

  return null;
}
