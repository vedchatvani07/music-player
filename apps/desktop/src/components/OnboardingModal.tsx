/* Hallmark · genre: atmospheric · macrostructure: Modal · design-system: design.md · designed-as-app */
import React, { useState, useEffect, useMemo } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { Check, Sparkles, Search, ChevronRight, ArrowLeft, Loader2, Music, X, Layers } from 'lucide-react';
import { useAuthStore, sqliteSetSetting, sqliteGetSetting, api } from '@melo/ui';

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
}

const AVAILABLE_LANGUAGES = [
  { id: 'hindi', name: 'Hindi', native: 'हिन्दी', flag: '🇮🇳' },
  { id: 'punjabi', name: 'Punjabi', native: 'ਪੰਜਾਬੀ', flag: '👳' },
  { id: 'english', name: 'English', native: 'English', flag: '🌐' },
  { id: 'spanish', name: 'Spanish', native: 'Español', flag: '🇪🇸' },
  { id: 'kpop', name: 'K-Pop', native: '한국어', flag: '🇰🇷' },
  { id: 'tamil', name: 'Tamil', native: 'தமிழ்', flag: '🇮🇳' },
  { id: 'telugu', name: 'Telugu', native: 'తెలుగు', flag: '🇮🇳' },
  { id: 'malayalam', name: 'Malayalam', native: 'മലയാളം', flag: '🌴' },
  { id: 'bengali', name: 'Bengali', native: 'বাংলা', flag: '🇮🇳' },
  { id: 'french', name: 'French', native: 'Français', flag: '🇫🇷' },
  { id: 'latin', name: 'Latin / Reggaeton', native: 'Latino', flag: '💃' },
  { id: 'japanese', name: 'Japanese / J-Pop', native: '日本語', flag: '🇯🇵' },
];

const STARTER_ARTISTS: ArtistChoice[] = [
  // ── Bollywood & Soul ────────────────────────────────────────────────────────
  {
    id: 'arijit-singh',
    name: 'Arijit Singh',
    thumbnail: 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Bollywood & Soul',
    category: 'bollywood',
  },
  {
    id: 'atif-aslam',
    name: 'Atif Aslam',
    thumbnail: 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Romantic & Sufi',
    category: 'bollywood',
  },
  {
    id: 'shreya-ghoshal',
    name: 'Shreya Ghoshal',
    thumbnail: 'https://images.unsplash.com/photo-1534528741775-53994a69daeb?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Melody Queen',
    category: 'bollywood',
  },
  {
    id: 'kk',
    name: 'KK',
    thumbnail: 'https://images.unsplash.com/photo-1492562080023-ab3db95bfbce?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Timeless Soul',
    category: 'bollywood',
  },
  {
    id: 'sonu-nigam',
    name: 'Sonu Nigam',
    thumbnail: 'https://images.unsplash.com/photo-1506794778202-cad84cf45f1d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Classic Legend',
    category: 'bollywood',
  },
  {
    id: 'pritam',
    name: 'Pritam',
    thumbnail: 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Bollywood Hitmaker',
    category: 'bollywood',
  },
  {
    id: 'vishal-mishra',
    name: 'Vishal Mishra',
    thumbnail: 'https://images.unsplash.com/photo-1500648767791-00dcc994a43e?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Soulful & Raw',
    category: 'bollywood',
  },
  {
    id: 'mohit-chauhan',
    name: 'Mohit Chauhan',
    thumbnail: 'https://images.unsplash.com/photo-1492562080023-ab3db95bfbce?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Rockstar & Sufi',
    category: 'bollywood',
  },

  // ── Punjabi & Desi ──────────────────────────────────────────────────────────
  {
    id: 'diljit-dosanjh',
    name: 'Diljit Dosanjh',
    thumbnail: 'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=300&auto=format&fit=crop&q=80',
    subscribers: 'G.O.A.T. & Global Punjabi',
    category: 'punjabi',
  },
  {
    id: 'sidhu-moose-wala',
    name: 'Sidhu Moose Wala',
    thumbnail: 'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?w=300&auto=format&fit=crop&q=80',
    subscribers: '295 & Punjabi Legend',
    category: 'punjabi',
  },
  {
    id: 'ap-dhillon',
    name: 'AP Dhillon',
    thumbnail: 'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Brown Munde & Trap',
    category: 'punjabi',
  },
  {
    id: 'karan-aujla',
    name: 'Karan Aujla',
    thumbnail: 'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Winning Speech & Softly',
    category: 'punjabi',
  },
  {
    id: 'shubh',
    name: 'Shubh',
    thumbnail: 'https://images.unsplash.com/photo-1519085360753-af0119f7cbe7?w=300&auto=format&fit=crop&q=80',
    subscribers: 'No Love & Still Rollin',
    category: 'punjabi',
  },
  {
    id: 'amrinder-gill',
    name: 'Amrinder Gill',
    thumbnail: 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Judaa & Nostalgia',
    category: 'punjabi',
  },
  {
    id: 'b-praak',
    name: 'B Praak',
    thumbnail: 'https://images.unsplash.com/photo-1492562080023-ab3db95bfbce?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Filhall & Power Vocals',
    category: 'punjabi',
  },
  {
    id: 'honey-singh',
    name: 'Yo Yo Honey Singh',
    thumbnail: 'https://images.unsplash.com/photo-1500648767791-00dcc994a43e?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Desi Kalakaar',
    category: 'punjabi',
  },
  {
    id: 'badshah',
    name: 'Badshah',
    thumbnail: 'https://images.unsplash.com/photo-1522075469751-3a6694fb2f61?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Commercial Club & Rap',
    category: 'punjabi',
  },

  // ── Indian Hip-Hop / Rap ────────────────────────────────────────────────────
  {
    id: 'divine',
    name: 'DIVINE',
    thumbnail: 'https://images.unsplash.com/photo-1492562080023-ab3db95bfbce?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Gully Gang & Kohinoor',
    category: 'hiphop',
  },
  {
    id: 'mc-stan',
    name: 'MC Stan',
    thumbnail: 'https://images.unsplash.com/photo-1519085360753-af0119f7cbe7?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Insaan & Pune Trap',
    category: 'hiphop',
  },
  {
    id: 'seedhe-maut',
    name: 'Seedhe Maut',
    thumbnail: 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Nayaab & TBSM',
    category: 'hiphop',
  },
  {
    id: 'king',
    name: 'King',
    thumbnail: 'https://images.unsplash.com/photo-1506794778202-cad84cf45f1d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Maan Meri Jaan & Pop',
    category: 'hiphop',
  },

  // ── Indie & Acoustic ────────────────────────────────────────────────────────
  {
    id: 'anuv-jain',
    name: 'Anuv Jain',
    thumbnail: 'https://images.unsplash.com/photo-1511671782779-c97d3d27a1d4?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Husn & Acoustic Soul',
    category: 'indie',
  },
  {
    id: 'prateek-kuhad',
    name: 'Prateek Kuhad',
    thumbnail: 'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=300&auto=format&fit=crop&q=80',
    subscribers: 'cold/mess & Indie Folk',
    category: 'indie',
  },
  {
    id: 'jasleen-royal',
    name: 'Jasleen Royal',
    thumbnail: 'https://images.unsplash.com/photo-1517841905240-472988babdf9?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Heeriye & Indie Pop',
    category: 'indie',
  },

  // ── South Indian Heavyweights ───────────────────────────────────────────────
  {
    id: 'anirudh-ravichander',
    name: 'Anirudh Ravichander',
    thumbnail: 'https://images.unsplash.com/photo-1519085360753-af0119f7cbe7?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Rockstar of Tamil & Telugu',
    category: 'south',
  },
  {
    id: 'ar-rahman',
    name: 'A.R. Rahman',
    thumbnail: 'https://images.unsplash.com/photo-1506794778202-cad84cf45f1d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Mozart of Madras & Global Legend',
    category: 'south',
  },
  {
    id: 'sid-sriram',
    name: 'Sid Sriram',
    thumbnail: 'https://images.unsplash.com/photo-1500648767791-00dcc994a43e?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Carnatic Soul & Cinematic Hits',
    category: 'south',
  },

  // ── Global Pop & Hits ───────────────────────────────────────────────────────
  {
    id: 'the-weeknd',
    name: 'The Weeknd',
    thumbnail: 'https://images.unsplash.com/photo-1501386761578-eac5c94b800a?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Starboy & Blinding Lights',
    category: 'pop',
  },
  {
    id: 'taylor-swift',
    name: 'Taylor Swift',
    thumbnail: 'https://images.unsplash.com/photo-1517841905240-472988babdf9?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Global Pop Phenomenon',
    category: 'pop',
  },
  {
    id: 'drake',
    name: 'Drake',
    thumbnail: 'https://images.unsplash.com/photo-1500648767791-00dcc994a43e?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Certified Lover Boy',
    category: 'pop',
  },
  {
    id: 'billie-eilish',
    name: 'Billie Eilish',
    thumbnail: 'https://images.unsplash.com/photo-1534528741775-53994a69daeb?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Birds of a Feather',
    category: 'pop',
  },
  {
    id: 'bruno-mars',
    name: 'Bruno Mars',
    thumbnail: 'https://images.unsplash.com/photo-1519085360753-af0119f7cbe7?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Die With A Smile & Funk',
    category: 'pop',
  },
  {
    id: 'dua-lipa',
    name: 'Dua Lipa',
    thumbnail: 'https://images.unsplash.com/photo-1534528741775-53994a69daeb?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Levitating & Disco Pop',
    category: 'pop',
  },
  {
    id: 'ed-sheeran',
    name: 'Ed Sheeran',
    thumbnail: 'https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Shape of You & Acoustic',
    category: 'pop',
  },
  {
    id: 'justin-bieber',
    name: 'Justin Bieber',
    thumbnail: 'https://images.unsplash.com/photo-1500648767791-00dcc994a43e?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Peaches & Global R&B',
    category: 'pop',
  },
  {
    id: 'eminem',
    name: 'Eminem',
    thumbnail: 'https://images.unsplash.com/photo-1492562080023-ab3db95bfbce?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Rap God & Houdini',
    category: 'hiphop',
  },
  {
    id: 'travis-scott',
    name: 'Travis Scott',
    thumbnail: 'https://images.unsplash.com/photo-1506794778202-cad84cf45f1d?w=300&auto=format&fit=crop&q=80',
    subscribers: 'FE!N & Astroworld',
    category: 'hiphop',
  },
  {
    id: 'bad-bunny',
    name: 'Bad Bunny',
    thumbnail: 'https://images.unsplash.com/photo-1514525253161-7a46d19cd819?w=300&auto=format&fit=crop&q=80',
    subscribers: 'Urbano Latino Superstar',
    category: 'pop',
  },
  {
    id: 'bts',
    name: 'BTS',
    thumbnail: 'https://images.unsplash.com/photo-1501386761578-eac5c94b800a?w=300&auto=format&fit=crop&q=80',
    subscribers: 'K-Pop Superstars',
    category: 'pop',
  },
  {
    id: 'blackpink',
    name: 'Blackpink',
    thumbnail: 'https://images.unsplash.com/photo-1517841905240-472988babdf9?w=300&auto=format&fit=crop&q=80',
    subscribers: 'K-Pop Queens',
    category: 'pop',
  },
  {
    id: 'coldplay',
    name: 'Coldplay',
    thumbnail: 'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=300&auto=format&fit=crop&q=80',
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
            className="w-full h-full object-cover rounded-full bg-zinc-800"
            onError={(e) => {
              const target = e.target as HTMLImageElement;
              if (!target.src.includes('ui-avatars.com')) {
                target.src = `https://ui-avatars.com/api/?name=${encodeURIComponent(artist.name)}&background=27272a&color=fff&size=256&font-size=0.33`;
              }
            }}
          />
        </div>
        {isSelected && (
          <div className="absolute top-0 right-0 w-5 h-5 rounded-full bg-primary text-black flex items-center justify-center shadow-lg">
            <Check className="w-3 h-3 stroke-[3]" />
          </div>
        )}
      </div>

      <span className="text-xs font-bold text-white group-hover:text-primary transition-colors line-clamp-1 w-full">
        {artist.name}
      </span>
      {artist.subscribers && (
        <span className="text-[10px] text-zinc-500 line-clamp-1 mt-0.5">
          {artist.subscribers}
        </span>
      )}
    </button>
  );
};

export function OnboardingModal({ isOpen, onClose, onComplete }: OnboardingModalProps) {
  const { user, updateUser } = useAuthStore();
  const [step, setStep] = useState<1 | 2>(1);
  const [username, setUsername] = useState(user?.username || user?.name || '');
  const [selectedLanguages, setSelectedLanguages] = useState<string[]>(['Hindi', 'Punjabi', 'English']);
  const [selectedArtists, setSelectedArtists] = useState<ArtistChoice[]>([STARTER_ARTISTS[0], STARTER_ARTISTS[8], STARTER_ARTISTS[9]]);
  const [activeCategory, setActiveCategory] = useState<string>('all');
  const [searchQuery, setSearchQuery] = useState('');
  const [liveSearchResults, setLiveSearchResults] = useState<ArtistChoice[]>([]);
  const [isSearching, setIsSearching] = useState(false);
  const [isSubmitting, setIsSubmitting] = useState(false);

  // Load existing preferences and username if available
  useEffect(() => {
    sqliteGetSetting('melo_username').then((un) => {
      if (un) setUsername(un);
      else if (user?.username || user?.name) setUsername(user.username || user.name || '');
    });

    sqliteGetSetting('melo_user_preferences').then((raw) => {
      if (raw) {
        try {
          const parsed = JSON.parse(raw);
          if (parsed.languages?.length) setSelectedLanguages(parsed.languages);
          if (parsed.favoriteArtists?.length) setSelectedArtists(parsed.favoriteArtists);
        } catch {}
      } else if (typeof window !== 'undefined') {
        const ls = localStorage.getItem('melo_user_preferences');
        if (ls) {
          try {
            const parsed = JSON.parse(ls);
            if (parsed.languages?.length) setSelectedLanguages(parsed.languages);
            if (parsed.favoriteArtists?.length) setSelectedArtists(parsed.favoriteArtists);
          } catch {}
        }
      }
    });
  }, [isOpen, user]);

  // Live Infinite Global Catalog Search via Apple iTunes API
  useEffect(() => {
    if (!searchQuery.trim() || searchQuery.trim().length < 2) {
      setLiveSearchResults([]);
      setIsSearching(false);
      return;
    }

    const timer = setTimeout(async () => {
      setIsSearching(true);
      try {
        const res = await api.get(`/music/search?q=${encodeURIComponent(searchQuery.trim())}&type=artist`);
        if (res.data?.data?.artists) {
          const artistsData = res.data.data.artists;
          const uniqueArtists = new Map<string, ArtistChoice>();
          
          artistsData.forEach((item: any) => {
            const rawName = typeof item.name === 'string' ? item.name : (item.name?.toString?.() || 'Unknown Artist');
            let normalizedKey = rawName.toLowerCase().trim();
            
            // Deduplicate Topic and VEVO channels
            normalizedKey = normalizedKey.replace(/ - topic$/, '').replace(/vevo$/, '').trim();

            if (!uniqueArtists.has(normalizedKey)) {
              let cleanName = rawName;
              if (cleanName.toLowerCase().endsWith(' - topic')) cleanName = cleanName.slice(0, -8);
              if (cleanName.toLowerCase().endsWith('vevo')) cleanName = cleanName.slice(0, -4);

              uniqueArtists.set(normalizedKey, {
                id: item.id,
                name: cleanName,
                thumbnail: item.thumbnail || `https://ui-avatars.com/api/?name=${encodeURIComponent(cleanName)}&background=27272a&color=fff&size=256&font-size=0.33`,
                subscribers: item.subscribers || 'Global Artist',
              });
            }
          });
          
          const found = Array.from(uniqueArtists.values());
          if (found.length > 0) {
            setLiveSearchResults(found);
          }
        }
      } catch (err) {
        console.debug('Live catalog search:', err);
      } finally {
        setIsSearching(false);
      }
    }, 320);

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
    const finalUsername = username.trim() || user?.name || user?.username || 'Melo Listener';
    const prefs: UserPreferences = {
      languages: selectedLanguages,
      favoriteArtists: selectedArtists,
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
      updateUser({
        name: finalUsername,
        username: finalUsername,
        hasCompletedOnboarding: true,
        preferences: prefs,
      });

      onComplete(prefs);
      onClose();
    } catch (e) {
      console.warn('Failed saving preferences:', e);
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
                <img src="/logo.png" alt="MELØ" className="w-8 h-8 object-contain drop-shadow-[0_0_12px_rgba(245,158,11,0.4)]" />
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
                  <span className="absolute left-3.5 top-1/2 -translate-y-1/2 text-primary font-bold text-sm">@</span>
                  <input
                    type="text"
                    required
                    value={username}
                    onChange={(e) => setUsername(e.target.value)}
                    placeholder="Enter username (e.g. warrior69)"
                    className="w-full pl-8 pr-4 py-2 rounded-xl bg-zinc-950/70 border border-white/10 text-white text-xs placeholder-zinc-500 focus:outline-none focus:border-primary font-medium"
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
                          <span className="text-base">{lang.flag}</span>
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

              <div className="flex items-center justify-between pt-4 mt-3 border-t border-white/10">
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
              <div className="flex items-center justify-between pt-4 mt-3 border-t border-white/10">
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
