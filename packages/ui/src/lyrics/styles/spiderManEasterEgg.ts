/**
 * Unified Spider-Man Soundtrack & Theme Easter Egg Detector
 * Single source of truth for era detection across Lyrics, AURØ Edge Glow,
 * Progress Bars, Player Bar, Now Playing, and WebStyle emblems.
 */

export type SpiderManEra = 'tasm2' | 'raimi' | 'mcu' | 'spiderverse';

function normalizeMeta(input?: string): string {
  if (!input) return '';
  return input
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/['’`]/g, '')
    .replace(/&/g, ' and ')
    .replace(/\$/g, 's')
    .replace(/\((?:feat|ft|with)\.?[^)]*\)/gi, ' ')
    .replace(/\[[^\]]*\]/g, ' ')
    .replace(/\((?:remaster(?:ed)?(?:\s*\d+)?|deluxe[^)]*|explicit|single version|album version|original motion picture[^)]*)\)/gi, ' ')
    .replace(/[^a-z0-9\s]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

interface TrackRule {
  title: string;
  artists?: string[]; // Match if artist contains any entry (or skipped when artists omitted)
  exactTitle?: boolean;
}

function matchesRules(normTitle: string, normArtist: string, rules: TrackRule[]): boolean {
  if (!normTitle) return false;
  for (const rule of rules) {
    const titleMatched = rule.exactTitle
      ? normTitle === rule.title || normTitle.startsWith(`${rule.title} `)
      : normTitle === rule.title || normTitle.includes(rule.title);
    if (!titleMatched) continue;

    if (!rule.artists || rule.artists.length === 0) {
      return true;
    }
    if (normArtist && rule.artists.some((a) => normArtist.includes(a))) {
      return true;
    }
  }
  return false;
}

const SPIDERVERSE_RULES: TrackRule[] = [
  { title: 'sunflower', artists: ['post malone', 'swae lee'] },
  { title: 'whats up danger' },
  { title: 'scared of the dark', artists: ['lil wayne', 'ty dolla', 'xxxtentacion'] },
  { title: 'elevate', artists: ['dj khalil', 'denzel curry', 'ynw melly', 'sway'] },
  { title: 'start a riot', artists: ['duckwrth', 'shaboozey'] },
  { title: 'hide', artists: ['juice wrld', 'seezyn'] },
  { title: 'memories', artists: ['thutmose'] },
  { title: 'way up', artists: ['jaden'] },
  { title: 'invincible', artists: ['amine'] },
  { title: 'annihilate', artists: ['metro boomin', 'swae lee', 'lil wayne', 'offset'] },
  { title: 'am i dreaming', artists: ['metro boomin', 'asap rocky', 'roisee'] },
  { title: 'calling', artists: ['metro boomin', 'swae lee', 'nav', 'a boogie'] },
  { title: 'self love', artists: ['metro boomin', 'coi leray'] },
  { title: 'mona lisa', artists: ['dominic fike'] },
  { title: 'hummingbird', artists: ['metro boomin', 'james blake'] },
  { title: 'silk and cologne', artists: ['ei8ht', 'offset', 'metro boomin'] },
  { title: 'link up', artists: ['metro boomin', 'don toliver', 'wizkid', 'beam'] },
  { title: 'nonviolent communication', artists: ['metro boomin', 'james blake', 'asap rocky', '21 savage'] },
  { title: 'nas morales' },
  { title: 'all the way live', artists: ['metro boomin', 'future', 'lil uzi'] },
  { title: 'danger spider', artists: ['offset', 'jid'] },
  { title: 'home', artists: ['metro boomin', 'don toliver', 'lil uzi'] },
];

const MCU_RULES: TrackRule[] = [
  { title: 'left hand free', artists: ['alt j', 'altj'] },
  { title: 'blitzkrieg bop', artists: ['ramones'] },
  { title: 'save it for later', artists: ['english beat', 'the beat', 'beat'] },
  { title: 'a message to you rudy', artists: ['specials'] },
  { title: 'i wanna be your boyfriend', artists: ['ramones'] },
  { title: 'spider man homecoming suite' },
  { title: 'i wanna be sedated', artists: ['ramones'] },
  { title: 'cant you hear me knocking', artists: ['rolling stones'] },
  { title: 'time to pretend', artists: ['mgmt'] },
  { title: 'the underdog', artists: ['spoon'] },
  { title: 'space age love song', artists: ['flock of seagulls'] },
  { title: 'back in black', artists: ['ac dc', 'acdc'] },
  { title: 'bongo cha cha cha', artists: ['caterina valente'] },
  { title: 'town called malice', artists: ['the jam', 'jam'] },
  { title: 'vacation', artists: ['go gos', 'gogos'] },
  { title: 'oh yeah', artists: ['steve lacy'] },
  { title: 'loser', artists: ['tame impala'] },
];

const RAIMI_RULES: TrackRule[] = [
  { title: 'hero', artists: ['chad kroeger', 'josey scott'], exactTitle: true },
  { title: 'vindicated', artists: ['dashboard confessional'] },
  { title: 'signal fire', artists: ['snow patrol'] },
  { title: 'hold on', artists: ['jet'], exactTitle: true },
  { title: 'ordinary', artists: ['train'], exactTitle: true },
  { title: 'we are', artists: ['ana johnsson'], exactTitle: true },
  { title: 'drive that funky soul', artists: ['james brown'] },
  { title: 'raindrops keep fallin', artists: ['thomas'] },
  { title: 'what were all about', artists: ['sum 41'] },
  { title: 'gifts and curses', artists: ['yellowcard'] },
];

const TASM_RULES: TrackRule[] = [
  { title: 'gone gone gone', artists: ['phillip phillips'] },
  { title: 'its on again', artists: ['alicia keys', 'kendrick lamar'] },
  { title: 'honest', artists: ['neighbourhood'], exactTitle: true },
  { title: 'song for zula', artists: ['phosphorescent'] },
  { title: 'here', artists: ['pharrell'], exactTitle: true },
  { title: 'thats my man', artists: ['liz'] },
  { title: 'my enemy', artists: ['hans zimmer', 'pharrell'] },
  { title: 'til kingdom come', artists: ['coldplay'] },
];

/**
 * Single source of truth for Spider-Man Easter egg detection & film era routing.
 * Returns null for non-Spider-Man songs so WebStyle, AURØ, and ProgressBar stay clean.
 */
export function getSpiderManEra(
  title?: string,
  artist?: string,
  album?: string
): SpiderManEra | null {
  const normTitle = normalizeMeta(title);
  const normArtist = normalizeMeta(artist);
  const normAlbum = normalizeMeta(album);
  const combinedTitleAlbum = `${normTitle} ${normAlbum}`.trim();
  const combinedAll = `${normTitle} ${normArtist} ${normAlbum}`.trim();

  if (!combinedAll) return null;

  // 1. Spider-Verse (Miles Morales)
  if (
    combinedTitleAlbum.includes('spider verse') ||
    combinedTitleAlbum.includes('spiderverse') ||
    combinedTitleAlbum.includes('into the spider') ||
    combinedTitleAlbum.includes('across the spider') ||
    combinedTitleAlbum.includes('beyond the spider') ||
    combinedAll.includes('miles morales') ||
    (combinedTitleAlbum.includes('prowler') &&
      (combinedAll.includes('daniel pemberton') || combinedAll.includes('spider') || combinedTitleAlbum.includes('the prowler'))) ||
    matchesRules(normTitle, normArtist, SPIDERVERSE_RULES)
  ) {
    return 'spiderverse';
  }

  // 2. MCU (Tom Holland — Homecoming / Far From Home / No Way Home)
  if (
    combinedTitleAlbum.includes('homecoming') ||
    combinedTitleAlbum.includes('far from home') ||
    combinedTitleAlbum.includes('no way home') ||
    combinedTitleAlbum.includes('arachnoverture') ||
    (normArtist.includes('michael giacchino') && (normTitle.includes('spider') || normAlbum.includes('spider'))) ||
    matchesRules(normTitle, normArtist, MCU_RULES)
  ) {
    return 'mcu';
  }

  // 3. Amazing Spider-Man (Andrew Garfield — checked before Raimi numeric 'spider man 2')
  if (
    combinedTitleAlbum.includes('amazing spider man') ||
    combinedTitleAlbum.includes('amazing spiderman') ||
    combinedTitleAlbum.includes('tasm') ||
    combinedTitleAlbum.includes('electro suite') ||
    combinedTitleAlbum.includes('youre that spider guy') ||
    matchesRules(normTitle, normArtist, TASM_RULES)
  ) {
    return 'tasm2';
  }

  // 4. Raimi Trilogy (Tobey Maguire — Spider-Man 1, 2 & 3)
  if (
    combinedTitleAlbum.includes('spider man 2') ||
    combinedTitleAlbum.includes('spiderman 2') ||
    combinedTitleAlbum.includes('spider man 3') ||
    combinedTitleAlbum.includes('spiderman 3') ||
    combinedTitleAlbum.includes('black suit theme') ||
    combinedTitleAlbum.includes('responsibility theme') ||
    (normArtist.includes('danny elfman') && (normTitle.includes('spider') || normAlbum.includes('spider'))) ||
    (normArtist.includes('christopher young') && (normTitle.includes('spider') || normAlbum.includes('spider'))) ||
    matchesRules(normTitle, normArtist, RAIMI_RULES)
  ) {
    return 'raimi';
  }

  // 5. Generic Spider-Man fallback -> TASM 2
  if (combinedTitleAlbum.includes('spider man') || combinedTitleAlbum.includes('spiderman')) {
    return 'tasm2';
  }

  return null;
}

/**
 * Unified Easter egg boolean derived directly from getSpiderManEra.
 */
export function isSpiderManTrack(
  title?: string,
  artist?: string,
  album?: string
): boolean {
  return getSpiderManEra(title, artist, album) !== null;
}
