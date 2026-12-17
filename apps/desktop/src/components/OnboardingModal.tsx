/* Hallmark · genre: atmospheric · macrostructure: Modal · design-system: design.md · designed-as-app */
import React, { useState, useEffect, useMemo } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { Check, Sparkles, Search, ChevronRight, ArrowLeft, Loader2, Music, X, Layers } from 'lucide-react';
import { useAuthStore, sqliteSetSetting, sqliteGetSetting, api, seedTasteFromOnboarding, useUIStore, formatUsername, formatUsernameLive, type MoodDial } from '@melo/ui';
import { useQueryClient } from '@tanstack/react-query';

export interface ArtistChoice {
  id: string;
  name: string;
  thumbnail: string;
  subscribers?: string;
  category?: 'bollywood' | 'punjabi' | 'hiphop' | 'pop' | 'south' | 'indie';
}

export interface UserPreferences {
  languages: string[];
  favoriteArtists: ArtistChoice[];
  genres?: string[];
  mood?: MoodDial;
}

const AVAILABLE_LANGUAGES = [
  { id: 'hindi', name: 'Hindi', native: 'हिन्दी', code: 'HI' },
  { id: 'punjabi', name: 'Punjabi', native: 'ਪੰਜਾਬੀ', code: 'PA' },
  { id: 'english', name: 'English', native: 'English', code: 'EN' },
  { id: 'spanish', name: 'Spanish', native: 'Español', code: 'ES' },
  { id: 'kpop', name: 'K-Pop', native: '한국어', code: 'KO' },
  { id: 'tamil', name: 'Tamil', native: 'தமிழ்', code: 'TA' },
  { id: 'telugu', name: 'Telugu', native: 'తెలుగు', code: 'TE' },
  { id: 'malayalam', name: 'Malayalam', native: 'മലയാളം', code: 'ML' },
  { id: 'bengali', name: 'Bengali', native: 'বাংলা', code: 'BN' },
  { id: 'french', name: 'French', native: 'Français', code: 'FR' },
  { id: 'latin', name: 'Latin / Reggaeton', native: 'Latino', code: 'LA' },
  { id: 'japanese', name: 'Japanese / J-Pop', native: '日本語', code: 'JA' },
];

const STARTER_ARTISTS: ArtistChoice[] = [
  // ── Bollywood & Soul ────────────────────────────────────────────────────────
  {
    id: 'arijit-singh',
    name: 'Arijit Singh',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/ac5350cff290edd5b69fa584b8b1bd4f/500x500-000000-80-0-0.jpg',
    subscribers: 'Bollywood & Soul',
    category: 'bollywood',
  },
  {
    id: 'atif-aslam',
    name: 'Atif Aslam',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/0ea90444148fff9c11d77f06a344724e/500x500-000000-80-0-0.jpg',
    subscribers: 'Romantic & Sufi',
    category: 'bollywood',
  },
  {
    id: 'shreya-ghoshal',
    name: 'Shreya Ghoshal',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/3bb832d37d10ff2affcfa9afdc7c68a0/500x500-000000-80-0-0.jpg',
    subscribers: 'Melody Queen',
    category: 'bollywood',
  },
  {
    id: 'kk',
    name: 'KK',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/e118eeb5332fe76610d4b355fdb61b03/500x500-000000-80-0-0.jpg',
    subscribers: 'Timeless Soul',
    category: 'bollywood',
  },
  {
    id: 'sonu-nigam',
    name: 'Sonu Nigam',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/812220125c4f0db57050438b65afcf78/500x500-000000-80-0-0.jpg',
    subscribers: 'Classic Legend',
    category: 'bollywood',
  },
  {
    id: 'pritam',
    name: 'Pritam',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/d4914ccd414067cd5e2c108867079a85/500x500-000000-80-0-0.jpg',
    subscribers: 'Bollywood Hitmaker',
    category: 'bollywood',
  },
  {
    id: 'vishal-mishra',
    name: 'Vishal Mishra',
    thumbnail: 'https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/c6/6a/a3/c66aa366-4522-14b8-c629-7cfee5422fc0/Saiyaara_Album_Cover.jpg/600x600bb.jpg',
    subscribers: 'Soulful & Raw',
    category: 'bollywood',
  },
  {
    id: 'mohit-chauhan',
    name: 'Mohit Chauhan',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/f9533880207ac5714b65e760e5686af8/500x500-000000-80-0-0.jpg',
    subscribers: 'Rockstar & Sufi',
    category: 'bollywood',
  },

  // ── Punjabi & Desi ──────────────────────────────────────────────────────────
  {
    id: 'diljit-dosanjh',
    name: 'Diljit Dosanjh',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/79b85e695e0ca6529e56bf3b628e92bd/500x500-000000-80-0-0.jpg',
    subscribers: 'G.O.A.T. & Global Punjabi',
    category: 'punjabi',
  },
  {
    id: 'sidhu-moose-wala',
    name: 'Sidhu Moose Wala',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/f559ebe3851db26a6a47a76b1d95748f/500x500-000000-80-0-0.jpg',
    subscribers: '295 & Punjabi Legend',
    category: 'punjabi',
  },
  {
    id: 'ap-dhillon',
    name: 'AP Dhillon',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/52594ac9fa763dc163ed13d21cb130ec/500x500-000000-80-0-0.jpg',
    subscribers: 'Brown Munde & Trap',
    category: 'punjabi',
  },
  {
    id: 'karan-aujla',
    name: 'Karan Aujla',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/a91a1d5ea91e85e4f0966569b50e8d6a/500x500-000000-80-0-0.jpg',
    subscribers: 'Winning Speech & Softly',
    category: 'punjabi',
  },
  {
    id: 'shubh',
    name: 'Shubh',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/66c1e15679704beb01c912eb6668de14/500x500-000000-80-0-0.jpg',
    subscribers: 'No Love & Still Rollin',
    category: 'punjabi',
  },
  {
    id: 'amrinder-gill',
    name: 'Amrinder Gill',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/5aeb79911edf58edd9b1829973a38f5c/500x500-000000-80-0-0.jpg',
    subscribers: 'Judaa & Nostalgia',
    category: 'punjabi',
  },
  {
    id: 'b-praak',
    name: 'B Praak',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/efe513aabaa0a94c4db307ac3431b833/500x500-000000-80-0-0.jpg',
    subscribers: 'Filhall & Power Vocals',
    category: 'punjabi',
  },
  {
    id: 'honey-singh',
    name: 'Yo Yo Honey Singh',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/7859b461c10352f02a11368905f0903f/500x500-000000-80-0-0.jpg',
    subscribers: 'Desi Kalakaar',
    category: 'punjabi',
  },
  {
    id: 'badshah',
    name: 'Badshah',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/5b90b89299a7d42f81d79afa263a85d2/500x500-000000-80-0-0.jpg',
    subscribers: 'Commercial Club & Rap',
    category: 'punjabi',
  },

  // ── Indian Hip-Hop / Rap ────────────────────────────────────────────────────
  {
    id: 'divine',
    name: 'DIVINE',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/500a263f7444ff211b379a36e9757a8e/500x500-000000-80-0-0.jpg',
    subscribers: 'Gully Gang & Kohinoor',
    category: 'hiphop',
  },
  {
    id: 'mc-stan',
    name: 'MC Stan',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/5a6fc1cf6fa0f4edadeebfaace93f612/500x500-000000-80-0-0.jpg',
    subscribers: 'Insaan & Pune Trap',
    category: 'hiphop',
  },
  {
    id: 'seedhe-maut',
    name: 'Seedhe Maut',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/dbd4cd0d5c2e3f1000b742542d3d7a07/500x500-000000-80-0-0.jpg',
    subscribers: 'Nayaab & TBSM',
    category: 'hiphop',
  },
  {
    id: 'king',
    name: 'King',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/a2abdf367a086764c0d8b0e8d8a6832c/500x500-000000-80-0-0.jpg',
    subscribers: 'Maan Meri Jaan & Pop',
    category: 'hiphop',
  },

  // ── Indie & Acoustic ────────────────────────────────────────────────────────
  {
    id: 'anuv-jain',
    name: 'Anuv Jain',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/eb0c0e91c8ad621b41178e0d66c81057/500x500-000000-80-0-0.jpg',
    subscribers: 'Husn & Acoustic Soul',
    category: 'indie',
  },
  {
    id: 'prateek-kuhad',
    name: 'Prateek Kuhad',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/7f69b3905ae630b3f7bcd826bd2dc46f/500x500-000000-80-0-0.jpg',
    subscribers: 'cold/mess & Indie Folk',
    category: 'indie',
  },
  {
    id: 'jasleen-royal',
    name: 'Jasleen Royal',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/c83791c10f0ec33e1d8a18b1a8ff9f84/500x500-000000-80-0-0.jpg',
    subscribers: 'Heeriye & Indie Pop',
    category: 'indie',
  },

  // ── South Indian Heavyweights ───────────────────────────────────────────────
  {
    id: 'anirudh-ravichander',
    name: 'Anirudh Ravichander',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/9da0a547b39e99bc35c6a9724aef91bf/500x500-000000-80-0-0.jpg',
    subscribers: 'Rockstar of Tamil & Telugu',
    category: 'south',
  },
  {
    id: 'ar-rahman',
    name: 'A.R. Rahman',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/bd34315ef977a62a9e28c1ab19bb8ac4/500x500-000000-80-0-0.jpg',
    subscribers: 'Mozart of Madras & Global Legend',
    category: 'south',
  },
  {
    id: 'sid-sriram',
    name: 'Sid Sriram',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/fbe3e1d17fc6958e047f011f74233f82/500x500-000000-80-0-0.jpg',
    subscribers: 'Carnatic Soul & Hits',
    category: 'south',
  },

  // ── Global Pop & Hits ───────────────────────────────────────────────────────
  {
    id: 'the-weeknd',
    name: 'The Weeknd',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/581693b4724a7fcfa754455101e13a44/500x500-000000-80-0-0.jpg',
    subscribers: 'Starboy & Blinding Lights',
    category: 'pop',
  },
  {
    id: 'taylor-swift',
    name: 'Taylor Swift',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/cc2495870fe1a792ad0cdb05501ad5ec/500x500-000000-80-0-0.jpg',
    subscribers: 'Global Pop Phenomenon',
    category: 'pop',
  },
  {
    id: 'drake',
    name: 'Drake',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/1051e7fd110f9d3e5e88cdc69c5f227b/500x500-000000-80-0-0.jpg',
    subscribers: 'Certified Lover Boy',
    category: 'pop',
  },
  {
    id: 'billie-eilish',
    name: 'Billie Eilish',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/8eab1a9a644889aabaca1e193e05f984/500x500-000000-80-0-0.jpg',
    subscribers: 'Birds of a Feather',
    category: 'pop',
  },
  {
    id: 'bruno-mars',
    name: 'Bruno Mars',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/90f0b5b11df4f87ee878f38569b5995b/500x500-000000-80-0-0.jpg',
    subscribers: 'Die With A Smile & Funk',
    category: 'pop',
  },
  {
    id: 'dua-lipa',
    name: 'Dua Lipa',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/877872aaf75694f11d53c318700ab2b5/500x500-000000-80-0-0.jpg',
    subscribers: 'Levitating & Disco Pop',
    category: 'pop',
  },
  {
    id: 'ed-sheeran',
    name: 'Ed Sheeran',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/d6bb84390641d8ae9118228d9544e53d/500x500-000000-80-0-0.jpg',
    subscribers: 'Shape of You & Acoustic',
    category: 'pop',
  },
  {
    id: 'justin-bieber',
    name: 'Justin Bieber',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/fe097f693cebf1f882e3da79e99e3bf9/500x500-000000-80-0-0.jpg',
    subscribers: 'Peaches & Global R&B',
    category: 'pop',
  },
  {
    id: 'eminem',
    name: 'Eminem',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/7fa738468c9a73ff98c1e1b78d622b81/500x500-000000-80-0-0.jpg',
    subscribers: 'Rap God & Houdini',
    category: 'hiphop',
  },
  {
    id: 'travis-scott',
    name: 'Travis Scott',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/8d8316146026d7e6ce377e314536df62/500x500-000000-80-0-0.jpg',
    subscribers: 'FE!N & Astroworld',
    category: 'hiphop',
  },
  {
    id: 'coldplay',
    name: 'Coldplay',
    thumbnail: 'https://cdn-images.dzcdn.net/images/artist/3087954bca22f306324912e5ac8375c3/500x500-000000-80-0-0.jpg',
    subscribers: 'Yellow & Viva La Vida',
    category: 'pop',
  },
];

const CATEGORIES = [
  { id: 'all', label: 'All Artists' },
  { id: 'bollywood', label: 'Bollywood & Soul' },
  { id: 'punjabi', label: 'Punjabi & Desi' },
  { id: 'hiphop', label: 'Hip-Hop & Rap' },
  { id: 'pop', label: 'Global Pop' },
  { id: 'indie', label: 'Indie & Acoustic' },
  { id: 'south', label: 'South Indian' },
];

interface OnboardingModalProps {
  isOpen: boolean;
  onClose: () => void;
  onComplete: (preferences: UserPreferences) => void;
}

const ArtistCard = ({ artist, isSelected, toggleArtist }: { artist: ArtistChoice; isSelected: boolean; toggleArtist: (a: ArtistChoice) => void }) => {
  return (
    <button
      type="button"
      onClick={() => toggleArtist(artist)}
      className="flex flex-col items-center p-2 rounded-2xl group relative text-center focus:outline-none hover:bg-white/5 transition-all cursor-pointer"
    >
      <div className="relative mb-2">
        <div
          className={`w-16 h-16 sm:w-18 sm:h-18 rounded-full overflow-hidden border-2 transition-all p-0.5 ${
            isSelected
              ? 'border-primary ring-4 ring-primary/25 shadow-[0_0_15px_rgba(16,185,129,0.25)] scale-105'
              : 'border-white/10 group-hover:border-white/30'
          }`}
        >
          <img
            src={artist.thumbnail}
            alt={artist.name}
            referrerPolicy="no-referrer"
            loading="eager"
            decoding="async"
            className="w-full h-full object-cover rounded-full bg-zinc-800"
            onError={(e) => {
              const target = e.target as HTMLImageElement;
              if (!target.src.includes('mzstatic.com') && !target.src.includes('ui-avatars.com')) {
                import('@melo/ui').then(({ fetchFastItunesArtwork }) => {
                  fetchFastItunesArtwork(artist.name, artist.name).then((art) => {
                    if (art) target.src = art;
                    else target.src = `https://ui-avatars.com/api/?name=${encodeURIComponent(artist.name)}&background=27272a&color=fff&size=256&font-size=0.33`;
                  }).catch(() => {
                    target.src = `https://ui-avatars.com/api/?name=${encodeURIComponent(artist.name)}&background=27272a&color=fff&size=256&font-size=0.33`;
                  });
                }).catch(() => {
                  target.src = `https://ui-avatars.com/api/?name=${encodeURIComponent(artist.name)}&background=27272a&color=fff&size=256&font-size=0.33`;
                });
              } else if (!target.src.includes('ui-avatars.com')) {
                target.src = `https://ui-avatars.com/api/?name=${encodeURIComponent(artist.name)}&background=27272a&color=fff&size=256&font-size=0.33`;
              }
            }}
          />
        </div>
        {isSelected ? (
          <div className="absolute top-0 right-0 w-5 h-5 rounded-full bg-primary text-black flex items-center justify-center shadow-lg">
            <Check className="w-3 h-3 stroke-[3]" />
          </div>
        ) : (
          <div className="absolute bottom-0 right-0 w-4 h-4 rounded-full bg-primary/20 border border-primary/40 text-primary flex items-center justify-center">
            <Check className="w-2.5 h-2.5 stroke-[3]" />
          </div>
        )}
      </div>

      <span className="text-xs font-bold text-white group-hover:text-primary transition-colors line-clamp-1 w-full" title={artist.name}>
        {artist.name}
      </span>
      {artist.subscribers && (
        <span className="text-[10px] text-zinc-400 line-clamp-1 mt-0.5 font-medium" title={artist.subscribers}>
          {artist.subscribers}
        </span>
      )}
    </button>
  );
};

export function OnboardingModal({ isOpen, onClose, onComplete }: OnboardingModalProps) {
  const { user, updateUser } = useAuthStore();
  const queryClient = useQueryClient();
  const [step, setStep] = useState<1 | 2>(1);
  const [username, setUsername] = useState(user?.username || user?.name || '');
  const [selectedLanguages, setSelectedLanguages] = useState<string[]>(['Hindi', 'Punjabi', 'English']);
  const [selectedArtists, setSelectedArtists] = useState<ArtistChoice[]>([STARTER_ARTISTS[0], STARTER_ARTISTS[8], STARTER_ARTISTS[9]]);
  const [selectedMood, setSelectedMood] = useState<MoodDial>(() => useUIStore.getState().moodDial || 'balanced');
  const [activeCategory, setActiveCategory] = useState<string>('all');
  const [searchQuery, setSearchQuery] = useState('');
  const [liveSearchResults, setLiveSearchResults] = useState<ArtistChoice[]>([]);
  const [isSearching, setIsSearching] = useState(false);
  const [isSubmitting, setIsSubmitting] = useState(false);

  // Load existing preferences and username if available
  useEffect(() => {
    sqliteGetSetting('melo_username').then((un) => {
      if (un) setUsername(formatUsername(un));
      else if (user?.username || user?.name) setUsername(formatUsername(user.username || user.name || ''));
    });

    sqliteGetSetting('melo_user_preferences').then((raw) => {
      if (raw) {
        try {
          const parsed = JSON.parse(raw);
          if (parsed.languages?.length) setSelectedLanguages(parsed.languages);
          if (parsed.favoriteArtists?.length) setSelectedArtists(parsed.favoriteArtists);
          if (parsed.mood === 'chill' || parsed.mood === 'balanced' || parsed.mood === 'hype') {
            setSelectedMood(parsed.mood);
          }
        } catch {}
      } else if (typeof window !== 'undefined') {
        const ls = localStorage.getItem('melo_user_preferences');
        if (ls) {
          try {
            const parsed = JSON.parse(ls);
            if (parsed.languages?.length) setSelectedLanguages(parsed.languages);
            if (parsed.favoriteArtists?.length) setSelectedArtists(parsed.favoriteArtists);
            if (parsed.mood === 'chill' || parsed.mood === 'balanced' || parsed.mood === 'hype') {
              setSelectedMood(parsed.mood);
            }
          } catch {}
        }
      }
    });
  }, [isOpen, user]);

  // Live Infinite Global Catalog Search via Deezer & Apple iTunes API
  useEffect(() => {
    if (!searchQuery.trim() || searchQuery.trim().length < 2) {
      setLiveSearchResults([]);
      setIsSearching(false);
      return;
    }

    const timer = setTimeout(async () => {
      setIsSearching(true);
      try {
        const q = searchQuery.trim();
        const uniqueArtists = new Map<string, ArtistChoice>();

        let smartFetch: typeof fetch = fetch;
        if (typeof window !== 'undefined') {
          try {
            const { fetch: tauriFetch } = await import('@tauri-apps/plugin-http');
            if (typeof tauriFetch === 'function') smartFetch = tauriFetch as any;
          } catch {}
        }

        // 1. Deezer Global Catalog Search via smartFetch (Verified HD Portraits + Fan Count)
        try {
          const deezerRes = await smartFetch(`https://api.deezer.com/search/artist?q=${encodeURIComponent(q)}&limit=8`, {
            signal: AbortSignal.timeout(3500),
          });
          if (deezerRes.ok) {
            const deezerData = await deezerRes.json();
            for (const item of (deezerData.data || [])) {
              const name = item.name?.trim();
              if (name) {
                const norm = name.toLowerCase();
                const pic = item.picture_big || item.picture_medium || item.picture;
                const fanCount = item.nb_fan ? `${Number(item.nb_fan).toLocaleString()} Fans` : 'Global Artist';

                uniqueArtists.set(norm, {
                  id: `deezer-${item.id}`,
                  name,
                  thumbnail: pic,
                  subscribers: fanCount,
                });
              }
            }
          }
        } catch (e) {
          console.debug('Deezer search error:', e);
        }

        // 2. JioSaavn Autocomplete (Instant Indian & Global verified artist CDN images)
        try {
          const jioRes = await smartFetch(`https://www.jiosaavn.com/api.php?__call=autocomplete.get&_format=json&query=${encodeURIComponent(q)}`, {
            signal: AbortSignal.timeout(3000),
          });
          if (jioRes.ok) {
            const jioData = await jioRes.json();
            for (const item of (jioData.artists?.data || [])) {
              const name = (item.title || item.name || '').trim();
              if (name) {
                const norm = name.toLowerCase();
                const pic = (item.image || '').replace('50x50', '500x500').replace('150x150', '500x500');
                if (uniqueArtists.has(norm)) {
                  if (!uniqueArtists.get(norm)!.thumbnail && pic) {
                    uniqueArtists.get(norm)!.thumbnail = pic;
                  }
                } else {
                  uniqueArtists.set(norm, {
                    id: item.id || `jio-${name}`,
                    name,
                    thumbnail: pic,
                    subscribers: item.description || 'Verified Artist',
                  });
                }
              }
            }
          }
        } catch {}

        // 3. Apple iTunes Artist & Song Search (Fuzzy spelling matching: 'weekend' -> 'The Weeknd')
        try {
          const itunesRes = await smartFetch(`https://itunes.apple.com/search?term=${encodeURIComponent(q)}&entity=song&limit=6`, {
            signal: AbortSignal.timeout(3000),
          });
          if (itunesRes.ok) {
            const itunesData = await itunesRes.json();
            for (const item of (itunesData.results || [])) {
              const name = item.artistName?.trim();
              if (name) {
                const norm = name.toLowerCase();
                const pic = item.artworkUrl100 ? item.artworkUrl100.replace('100x100bb', '600x600bb') : '';
                if (!uniqueArtists.has(norm)) {
                  uniqueArtists.set(norm, {
                    id: `itunes-${item.artistId}`,
                    name,
                    thumbnail: pic,
                    subscribers: item.primaryGenreName || 'Verified Artist',
                  });
                } else if (!uniqueArtists.get(norm)!.thumbnail && pic) {
                  uniqueArtists.get(norm)!.thumbnail = pic;
                }
              }
            }
          }
        } catch {}

        // Resolve any remaining missing thumbnails with artist portrait lookups
        const list = Array.from(uniqueArtists.values());
        for (const artist of list) {
          if (!artist.thumbnail) {
            try {
              const picRes = await smartFetch(`https://api.deezer.com/search/artist?q=${encodeURIComponent(artist.name)}&limit=1`, {
                signal: AbortSignal.timeout(2000),
              });
              if (picRes.ok) {
                const picData = await picRes.json();
                if (picData.data?.[0]?.picture_big) {
                  artist.thumbnail = picData.data[0].picture_big;
                }
              }
            } catch {}
          }
          if (!artist.thumbnail) {
            artist.thumbnail = `https://ui-avatars.com/api/?name=${encodeURIComponent(artist.name)}&background=27272a&color=fff&size=256&font-size=0.33`;
          }
        }

        // Sort so that artists matching query closely or with high fan counts appear first
        list.sort((a, b) => {
          const aExact = a.name.toLowerCase().includes(q.toLowerCase()) ? 1 : 0;
          const bExact = b.name.toLowerCase().includes(q.toLowerCase()) ? 1 : 0;
          return bExact - aExact;
        });

        if (list.length > 0) {
          setLiveSearchResults(list);
        }
      } catch (err) {
        console.debug('Live catalog search error:', err);
      } finally {
        setIsSearching(false);
      }
    }, 280);

    return () => clearTimeout(timer);
  }, [searchQuery]);

  const toggleLanguage = (name: string) => {
    setSelectedLanguages((prev) =>
      prev.includes(name) ? prev.filter((l) => l !== name) : [...prev, name]
    );
  };

  const toggleArtist = (artist: ArtistChoice) => {
    setSelectedArtists((prev) => {
      const exists = prev.some((a) => a.id === artist.id || a.name.toLowerCase() === artist.name.toLowerCase());
      if (exists) {
        return prev.filter((a) => a.id !== artist.id && a.name.toLowerCase() !== artist.name.toLowerCase());
      }
      return [...prev, artist];
    });
  };

  // Filtered artists based on search or category tabs
  const displayedArtists = useMemo(() => {
    if (searchQuery.trim().length >= 2) {
      if (liveSearchResults.length > 0) {
        return liveSearchResults;
      }
      const q = searchQuery.toLowerCase().trim();
      const matched = STARTER_ARTISTS.filter(
        (a) => a.name.toLowerCase().includes(q) || a.subscribers?.toLowerCase().includes(q)
      );
      if (matched.length > 0) return matched;
      return [
        {
          id: `custom-${q}`,
          name: searchQuery.trim(),
          thumbnail: 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=300&auto=format&fit=crop&q=80',
          subscribers: 'Add Custom Artist',
        },
      ];
    }

    if (activeCategory === 'all') {
      return STARTER_ARTISTS;
    }

    return STARTER_ARTISTS.filter((a) => a.category === activeCategory);
  }, [searchQuery, liveSearchResults, activeCategory]);

  const handleFinish = async () => {
    if (!username.trim()) {
      setStep(1);
      return;
    }
    if (selectedLanguages.length === 0) {
      setStep(1);
      return;
    }
    if (selectedArtists.length === 0) {
      setStep(2);
      return;
    }

    setIsSubmitting(true);
    const finalUsername = formatUsername(username) || formatUsername(user?.name || user?.username) || 'Listener';

    const categoryGenreMap: Record<string, string[]> = {
      bollywood: ['bollywood', 'romantic', 'soul'],
      punjabi: ['punjabi', 'bhangra'],
      hiphop: ['hip hop', 'rap', 'trap'],
      pop: ['pop', 'synthwave', 'dance'],
      indie: ['indie', 'acoustic'],
      south: ['south indian', 'carnatic'],
    };
    const inferredGenres = Array.from(
      new Set(
        selectedArtists.flatMap((a) => (a.category ? categoryGenreMap[a.category] || [a.category] : []))
      )
    );

    const prefs: UserPreferences = {
      languages: selectedLanguages,
      favoriteArtists: selectedArtists,
      genres: inferredGenres,
      mood: selectedMood,
    };

    try {
      await sqliteSetSetting('melo_username', finalUsername);
      await sqliteSetSetting('melo_user_preferences', JSON.stringify(prefs));
      await sqliteSetSetting('melo_has_completed_onboarding', 'true');
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_username', finalUsername);
        localStorage.setItem('melo_user_preferences', JSON.stringify(prefs));
        localStorage.setItem('melo_has_completed_onboarding', 'true');
        localStorage.setItem('melo_has_visited', 'true');
      }

      seedTasteFromOnboarding({
        artists: selectedArtists.map((a) => a.name),
        genres: inferredGenres,
        languages: selectedLanguages,
        mood: selectedMood,
      });
      useUIStore.getState().setMoodDial(selectedMood);

      updateUser({
        name: finalUsername,
        username: finalUsername,
        hasCompletedOnboarding: true,
        preferences: prefs,
      });

      queryClient.invalidateQueries({ queryKey: ['homeShelves'] }).catch(() => {});
      queryClient.invalidateQueries({ queryKey: ['home'] }).catch(() => {});

      onComplete(prefs);
      onClose();
    } catch (e) {
      console.warn('Failed saving preferences:', e);
      seedTasteFromOnboarding({
        artists: selectedArtists.map((a) => a.name),
        genres: inferredGenres,
        languages: selectedLanguages,
        mood: selectedMood,
      });
      useUIStore.getState().setMoodDial(selectedMood);
      queryClient.invalidateQueries({ queryKey: ['homeShelves'] }).catch(() => {});
      onComplete(prefs);
      onClose();
    } finally {
      setIsSubmitting(false);
    }
  };

  if (!isOpen) return null;

  return (
    <AnimatePresence>
      <div className="fixed inset-0 z-50 flex items-center justify-center p-4 sm:p-6 bg-zinc-950/80 backdrop-blur-xl select-none">
        <motion.div
          initial={{ opacity: 0, scale: 0.95, y: 16 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.95, y: 16 }}
          transition={{ duration: 0.22 }}
          className="w-full max-w-3xl bg-zinc-900/95 border border-white/10 border-t-white/20 rounded-3xl p-6 sm:p-8 shadow-2xl relative overflow-hidden backdrop-blur-2xl flex flex-col max-h-[88vh]"
        >
          {/* Header & Steps */}
          <div className="relative z-10 mb-5">
            <div className="flex items-center justify-between mb-3">
              <div className="flex items-center gap-2">
                <span className="w-2.5 h-2.5 rounded-full bg-primary animate-pulse" />
                <span className="text-xs font-bold text-primary uppercase tracking-widest">
                  Personalize Your Melody Feed
                </span>
              </div>
              <button
                onClick={onClose}
                className="p-1.5 rounded-full bg-white/5 hover:bg-white/10 text-zinc-400 hover:text-white transition-colors cursor-pointer"
              >
                <X className="w-4 h-4" />
              </button>
            </div>

            {/* Step progress line (Single locked token) */}
            <div className="w-full h-1.5 bg-white/10 rounded-full overflow-hidden">
              <div
                className="h-full bg-primary transition-all duration-300 rounded-full"
                style={{ width: step === 1 ? '50%' : '100%' }}
              />
            </div>
          </div>

          {/* ── STEP 1: USERNAME & LANGUAGE SELECTION ────────────────── */}
          {step === 1 && (
            <div className="flex-1 flex flex-col overflow-hidden relative z-10">
              <div className="flex items-center gap-3 mb-1">
                <img src="/logo.png" alt="MELØ" className="w-8 h-8 object-contain drop-shadow-[0_0_12px_var(--primary-glow)]" />
                <h2 className="font-heading text-xl sm:text-2xl font-black text-white tracking-tight">
                  Welcome to MELØ
                </h2>
              </div>
              <p className="font-data text-xs sm:text-sm text-zinc-400 mb-4">
                Set your username and select the languages you listen to.
              </p>

              {/* Username Input */}
              <div className="mb-4 p-3.5 rounded-2xl bg-white/5 border border-white/10 space-y-1.5">
                <label className="text-xs font-bold text-zinc-300 flex items-center justify-between">
                  <span>Your Username</span>
                  <span className="text-[10px] text-zinc-500 font-normal">Personalizes your profile & playlists</span>
                </label>
                <div className="relative">
                  <input
                    type="text"
                    required
                    value={username}
                    onChange={(e) => setUsername(formatUsernameLive(e.target.value))}
                    placeholder="Enter your name (e.g. Ved)"
                    className="w-full px-4 py-2 rounded-xl bg-zinc-950/70 border border-white/10 text-white text-xs placeholder-zinc-500 focus:outline-none focus:border-primary font-medium"
                  />
                </div>
              </div>

              <div className="mb-2">
                <h3 className="text-[11px] font-bold text-zinc-400 uppercase tracking-wider">Select Preferred Languages</h3>
              </div>

              <div className="flex-1 overflow-y-auto pr-1 grid grid-cols-2 sm:grid-cols-3 gap-2.5 max-h-[260px] scrollbar-thin scrollbar-thumb-white/10">
                {AVAILABLE_LANGUAGES.map((lang) => {
                  const isSelected = selectedLanguages.includes(lang.name);
                  return (
                    <button
                      key={lang.id}
                      type="button"
                      onClick={() => toggleLanguage(lang.name)}
                      className={`flex items-center justify-between p-3 rounded-2xl border transition-all text-left cursor-pointer ${
                        isSelected
                          ? 'bg-primary/15 border-primary ring-1 ring-primary/40 shadow-[0_0_15px_rgba(16,185,129,0.18)]'
                          : 'bg-white/5 border-white/10 hover:bg-white/10 hover:border-white/20'
                      }`}
                    >
                      <div className="min-w-0 pr-2">
                        <div className="flex items-center gap-2">
                          <span className="px-1.5 py-0.5 rounded bg-white/10 text-[10px] font-mono font-bold text-zinc-300 shrink-0">
                            {lang.code}
                          </span>
                          <span className="text-sm font-bold text-white truncate">{lang.name}</span>
                        </div>
                        <span className="text-[11px] text-zinc-400 block mt-0.5">{lang.native}</span>
                      </div>

                      <div
                        className={`w-5 h-5 rounded-full flex items-center justify-center transition-colors shrink-0 ${
                          isSelected ? 'bg-primary text-black' : 'border border-white/20'
                        }`}
                      >
                        {isSelected && <Check className="w-3.5 h-3.5 stroke-[3]" />}
                      </div>
                    </button>
                  );
                })}
              </div>

              <div className="mt-3 mb-1 flex items-center justify-between gap-3 px-1">
                <span className="text-[11px] font-bold text-zinc-400 uppercase tracking-wider">
                  Default Listening Mood
                </span>
                <div className="inline-flex items-center p-0.5 rounded-full bg-zinc-950/80 border border-white/10">
                  {(['chill', 'balanced', 'hype'] as MoodDial[]).map((mode) => (
                    <button
                      key={mode}
                      type="button"
                      onClick={() => setSelectedMood(mode)}
                      className={`px-3 py-1 rounded-full text-[11px] font-semibold transition-all cursor-pointer ${
                        selectedMood === mode
                          ? 'bg-primary text-zinc-950 font-bold'
                          : 'text-zinc-400 hover:text-white'
                      }`}
                    >
                      {mode === 'chill' ? 'Chill' : mode === 'hype' ? 'Hype' : 'Balanced'}
                    </button>
                  ))}
                </div>
              </div>

              <div className="flex items-center justify-between pt-4 mt-2 border-t border-white/10">
                <span className="text-xs text-zinc-400 font-medium">
                  {!username.trim()
                    ? 'Please enter a username'
                    : selectedLanguages.length === 0
                    ? 'Select at least 1 language'
                    : `${selectedLanguages.length} selected`}
                </span>
                <button
                  type="button"
                  disabled={selectedLanguages.length === 0 || !username.trim()}
                  onClick={() => setStep(2)}
                  className="flex items-center gap-2 px-6 py-2.5 rounded-full font-bold text-sm bg-primary hover:bg-amber-300 text-zinc-950 shadow-lg shadow-primary/20 transition-all hover:scale-105 active:scale-95 disabled:opacity-40 disabled:pointer-events-none cursor-pointer"
                >
                  <span>Continue to Artists</span>
                  <ChevronRight className="w-4 h-4" />
                </button>
              </div>
            </div>
          )}

          {/* ── STEP 2: ARTIST SELECTION ──────────────────────────────── */}
          {step === 2 && (
            <div className="flex-1 flex flex-col overflow-hidden relative z-10">
              <div className="flex items-center gap-2.5 mb-1">
                <button
                  type="button"
                  onClick={() => setStep(1)}
                  className="p-1.5 rounded-full bg-white/5 hover:bg-white/10 text-zinc-300 hover:text-white transition-colors cursor-pointer"
                >
                  <ArrowLeft className="w-4 h-4" />
                </button>
                <h2 className="font-heading text-xl sm:text-2xl font-black text-white tracking-tight">
                  Pick your favorite artists
                </h2>
              </div>
              <p className="font-data text-xs sm:text-sm text-zinc-400 mb-3.5 pl-8">
                Browse by genre below, or search for <strong className="text-white">any artist worldwide</strong>.
              </p>

              {/* Search Bar with Live Indicator */}
              <div className="relative mb-3">
                <Search className="w-4 h-4 text-zinc-400 absolute left-3.5 top-1/2 -translate-y-1/2 pointer-events-none" />
                <input
                  type="text"
                  placeholder="Search ANY artist worldwide (e.g. Kishore Kumar, Shreya Ghoshal, Eminem, Travis Scott)..."
                  value={searchQuery}
                  onChange={(e) => setSearchQuery(e.target.value)}
                  className="w-full pl-10 pr-10 py-2.5 rounded-xl bg-zinc-950/70 border border-white/10 text-white text-xs placeholder-zinc-500 focus:outline-none focus:border-primary font-medium"
                />
                {isSearching && (
                  <Loader2 className="w-4 h-4 text-primary animate-spin absolute right-3.5 top-1/2 -translate-y-1/2" />
                )}
              </div>

              {/* Category Filter Pills (When not actively searching) */}
              {!searchQuery.trim() && (
                <div className="flex items-center gap-1.5 overflow-x-auto pb-2.5 mb-2 scrollbar-none">
                  {CATEGORIES.map((cat) => (
                    <button
                      key={cat.id}
                      type="button"
                      onClick={() => setActiveCategory(cat.id)}
                      className={`px-3 py-1 rounded-full text-xs font-semibold whitespace-nowrap transition-all cursor-pointer ${
                        activeCategory === cat.id
                          ? 'bg-primary text-black font-bold shadow-md shadow-primary/20'
                          : 'bg-white/5 hover:bg-white/10 text-zinc-400 hover:text-white border border-white/10'
                      }`}
                    >
                      {cat.label}
                    </button>
                  ))}
                </div>
              )}

              {/* Artist Grid */}
              <div className="flex-1 overflow-y-auto pr-1 grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 gap-3 max-h-[300px] scrollbar-thin scrollbar-thumb-white/10">
                {displayedArtists.map((artist) => {
                  const isSelected = selectedArtists.some(
                    (a) => a.id === artist.id || a.name.toLowerCase() === artist.name.toLowerCase()
                  );
                  return (
                    <ArtistCard 
                      key={artist.id} 
                      artist={artist} 
                      isSelected={isSelected} 
                      toggleArtist={toggleArtist} 
                    />
                  );
                })}
              </div>

              {/* Footer Actions */}
              <div className="mt-3 mb-1 flex items-center justify-between gap-3 px-1">
                <span className="text-[11px] font-bold text-zinc-400 uppercase tracking-wider">
                  Default Listening Mood
                </span>
                <div className="inline-flex items-center p-0.5 rounded-full bg-zinc-950/80 border border-white/10">
                  {(['chill', 'balanced', 'hype'] as MoodDial[]).map((mode) => (
                    <button
                      key={mode}
                      type="button"
                      onClick={() => setSelectedMood(mode)}
                      className={`px-3 py-1 rounded-full text-[11px] font-semibold transition-all cursor-pointer ${
                        selectedMood === mode
                          ? 'bg-primary text-zinc-950 font-bold'
                          : 'text-zinc-400 hover:text-white'
                      }`}
                    >
                      {mode === 'chill' ? 'Chill' : mode === 'hype' ? 'Hype' : 'Balanced'}
                    </button>
                  ))}
                </div>
              </div>

              <div className="flex items-center justify-between pt-4 mt-2 border-t border-white/10">
                <span
                  className={`text-xs font-semibold px-3 py-1 rounded-full ${
                    selectedArtists.length >= 1
                      ? 'bg-amber-500/20 text-amber-400 border border-amber-500/30'
                      : 'bg-white/5 text-zinc-400'
                  }`}
                >
                  {selectedArtists.length} artists selected
                </span>

                <button
                  type="button"
                  disabled={selectedArtists.length === 0 || isSubmitting}
                  onClick={handleFinish}
                  className="flex items-center gap-2 px-7 py-2.5 rounded-full font-bold text-sm bg-primary hover:bg-amber-300 text-zinc-950 shadow-xl shadow-primary/20 transition-all hover:scale-105 active:scale-95 disabled:opacity-40 disabled:pointer-events-none cursor-pointer"
                >
                  {isSubmitting ? (
                    <>
                      <Loader2 className="w-4 h-4 animate-spin text-black" />
                      <span>Saving Feed...</span>
                    </>
                  ) : (
                    <>
                      <Sparkles className="w-4 h-4" />
                      <span>Complete & Tune Feed</span>
                    </>
                  )}
                </button>
              </div>
            </div>
          )}
        </motion.div>
      </div>
    </AnimatePresence>
  );
}
