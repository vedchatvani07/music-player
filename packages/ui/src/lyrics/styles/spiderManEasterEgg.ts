/**
 * Spider-Man Soundtrack Easter Egg Detector
 * Checks track title, artist, and album against iconic Spider-Man releases & franchise keywords.
 */

const DIRECT_KEYWORDS = [
  'spider-man',
  'spiderman',
  'spider-verse',
  'spiderverse',
  'across the spider',
  'into the spider',
  'no way home',
  'far from home',
  'homecoming',
  'amazing spider',
];

const ALWAYS_TITLES = [
  "what's up danger",
  'whats up danger',
  'am i dreaming',
  'drive that funky soul',
  'nas morales',
  'spider-man theme',
];

const TITLE_ARTIST_PAIRS: Array<{ title: string; artists: string[] }> = [
  { title: 'sunflower', artists: ['post malone', 'swae lee'] },
  { title: 'annihilate', artists: ['metro boomin', 'swae lee', 'lil wayne', 'offset'] },
  { title: 'calling', artists: ['metro boomin', 'nav', 'a boogie', 'swae lee'] },
  { title: 'self love', artists: ['metro boomin', 'coi leray'] },
  { title: 'scared of the dark', artists: ['lil wayne', 'ty dolla', 'xxxtentacion'] },
  { title: 'elevate', artists: ['dj khalil', 'denzel curry', 'ynw melly'] },
  { title: 'hummingbird', artists: ['metro boomin', 'james blake'] },
  { title: 'all the way live', artists: ['metro boomin', 'future', 'lil uzi'] },
  { title: 'mona lisa', artists: ['dominic fike'] },
  { title: 'hero', artists: ['chad kroeger', 'josey scott'] },
  { title: 'vindicated', artists: ['dashboard confessional'] },
  { title: 'signal fire', artists: ['snow patrol'] },
];

export function isSpiderManTrack(
  title?: string,
  artist?: string,
  album?: string
): boolean {
  const t = (title || '').toLowerCase().trim();
  const ar = (artist || '').toLowerCase().trim();
  const al = (album || '').toLowerCase().trim();

  if (!t && !ar && !al) return false;

  // 1. Direct Keyword Match in Title or Album
  for (const kw of DIRECT_KEYWORDS) {
    if (t.includes(kw) || al.includes(kw)) {
      return true;
    }
  }

  // 2. Iconic Soundtrack Track Match (Always matches title)
  for (const at of ALWAYS_TITLES) {
    if (t.includes(at)) {
      return true;
    }
  }

  // 3. Match Specific Title + Artist Pairs (avoids false positives on generic titles)
  for (const pair of TITLE_ARTIST_PAIRS) {
    if (t.includes(pair.title)) {
      for (const reqArt of pair.artists) {
        if (ar.includes(reqArt)) {
          return true;
        }
      }
    }
  }

  return false;
}
