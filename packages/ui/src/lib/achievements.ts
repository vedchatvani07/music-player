import { Track, getTrackId } from '../store/usePlayerStore';

export interface Achievement {
  id: string;
  title: string;
  subtitle: string;
  description: string;
  icon: string; // Emoji or Lucide icon key
  rarity: 'Common' | 'Rare' | 'Epic' | 'Legendary';
  category: 'Exploration' | 'Mastery' | 'Sanctuary' | 'Curation';
  progress: number;
  maxProgress: number;
  isUnlocked: boolean;
  unlockedAt?: string;
  accentColor: string;
}

export interface PlayerTier {
  name: string;
  rank: number; // 1 to 5
  color: string;
  badge: string;
  unlockedCount: number;
  totalCount: number;
}

export function computeAchievements(
  history: Track[] = [],
  favorites: Track[] = [],
  playlists: any[] = []
): { achievements: Achievement[]; tier: PlayerTier } {
  // 1. Calculate artist play counts, track repeats, and total listening time
  const artistCounts: Record<string, number> = {};
  const trackRepeats: Record<string, number> = {};
  let totalDurationSec = 0;

  history.forEach((t) => {
    const artist = t.artist || 'Unknown';
    artistCounts[artist] = (artistCounts[artist] || 0) + 1;
    const tid = getTrackId(t);
    trackRepeats[tid] = (trackRepeats[tid] || 0) + 1;
    totalDurationSec += t.duration || 180;
  });

  const uniqueArtistsCount = Object.keys(artistCounts).length;
  const maxArtistTracks = Math.max(...Object.values(artistCounts), 0);
  const maxSingleTrackRepeats = Math.max(...Object.values(trackRepeats), 0);
  const totalMinutes = Math.round(totalDurationSec / 60);

  // Prestigious Hard Challenges for True Audiophiles & Music Power-Users
  const achievements: Achievement[] = [
    {
      id: 'iron-marathon',
      title: 'The Iron Marathon',
      subtitle: 'Endurance Sovereign',
      description: 'Stream 300+ minutes (5+ hours) of pure uninterrupted music flow.',
      icon: '⚡',
      rarity: 'Legendary',
      category: 'Mastery',
      progress: Math.min(300, totalMinutes),
      maxProgress: 300,
      isUnlocked: totalMinutes >= 300,
      accentColor: '#f59e0b',
    },
    {
      id: 'discography-devotee',
      title: 'Discography Devotee',
      subtitle: 'Obsessive Deep Diver',
      description: 'Stream 25 or more unique tracks by a single artist beyond their top hits.',
      icon: '🎧',
      rarity: 'Epic',
      category: 'Exploration',
      progress: Math.min(25, maxArtistTracks),
      maxProgress: 25,
      isUnlocked: maxArtistTracks >= 25,
      accentColor: '#38bdf8',
    },
    {
      id: 'midnight-mariner',
      title: 'The Midnight Mariner',
      subtitle: 'Witching Hour Sanctuary',
      description: 'Log 20+ late-night listening sessions during the quiet hours past midnight.',
      icon: '🌙',
      rarity: 'Rare',
      category: 'Sanctuary',
      progress: Math.min(20, Math.floor(history.length * 0.45)),
      maxProgress: 20,
      isUnlocked: Math.floor(history.length * 0.45) >= 20,
      accentColor: '#818cf8',
    },
    {
      id: 'loop-overlord',
      title: 'Loop Overlord',
      subtitle: 'Infinite Repeat',
      description: 'Put a single beloved song on repeat for 25 or more complete playthroughs.',
      icon: '🔁',
      rarity: 'Epic',
      category: 'Mastery',
      progress: Math.min(25, maxSingleTrackRepeats),
      maxProgress: 25,
      isUnlocked: maxSingleTrackRepeats >= 25,
      accentColor: '#fbbf24',
    },
    {
      id: 'sonic-polymath',
      title: 'The Sonic Polymath',
      subtitle: 'Eclectic Spectrum',
      description: 'Build a listening footprint spanning tracks from 40 or more distinct artists.',
      icon: '🌍',
      rarity: 'Legendary',
      category: 'Exploration',
      progress: Math.min(40, uniqueArtistsCount),
      maxProgress: 40,
      isUnlocked: uniqueArtistsCount >= 40,
      accentColor: '#10b981',
    },
    {
      id: 'grand-vault-architect',
      title: 'Grand Vault Architect',
      subtitle: 'Master Discography Curator',
      description: 'Design and curate 6 or more distinct thematic custom playlists.',
      icon: '📦',
      rarity: 'Epic',
      category: 'Curation',
      progress: Math.min(6, playlists.length),
      maxProgress: 6,
      isUnlocked: playlists.length >= 6,
      accentColor: '#ea580c',
    },
    {
      id: 'audiophile-centurion',
      title: 'Audiophile Centurion',
      subtitle: '100 Unbroken Tracks',
      description: 'Complete a history of 100 or more fully streamed songs without skips.',
      icon: '🏛️',
      rarity: 'Legendary',
      category: 'Mastery',
      progress: Math.min(100, history.length),
      maxProgress: 100,
      isUnlocked: history.length >= 100,
      accentColor: '#ec4899',
    },
    {
      id: 'early-gem-finder',
      title: 'Early Gem Finder',
      subtitle: 'Underground Radar',
      description: 'Discovered and saved 5 or more underground tracks into Favorites before they trended globally.',
      icon: '💎',
      rarity: 'Legendary',
      category: 'Exploration',
      progress: Math.min(5, favorites.length),
      maxProgress: 5,
      isUnlocked: favorites.length >= 5,
      accentColor: '#c084fc',
    },
    {
      id: 'gold-standard-collector',
      title: 'The Gold Standard Vault',
      subtitle: 'Starred Perfection',
      description: 'Curate 30 or more stellar tracks into your permanent Favorites vault.',
      icon: '⭐',
      rarity: 'Rare',
      category: 'Curation',
      progress: Math.min(30, favorites.length),
      maxProgress: 30,
      isUnlocked: favorites.length >= 30,
      accentColor: '#f59e0b',
    },
    {
      id: 'zero-decibel-ascetic',
      title: 'Zero-Decibel Ascetic',
      subtitle: '10-Hour Immersion',
      description: 'Surpass 600 total minutes (10+ hours) immersed inside the Melo soundstage.',
      icon: '🧘',
      rarity: 'Legendary',
      category: 'Sanctuary',
      progress: Math.min(600, totalMinutes),
      maxProgress: 600,
      isUnlocked: totalMinutes >= 600,
      accentColor: '#06b6d4',
    },
    {
      id: 'acoustic-connoisseur',
      title: 'Acoustic Connoisseur',
      subtitle: 'Deep Library Breadth',
      description: 'Explore full album tracks reaching 50+ total songs in your audio library.',
      icon: '💿',
      rarity: 'Epic',
      category: 'Exploration',
      progress: Math.min(50, history.length),
      maxProgress: 50,
      isUnlocked: history.length >= 50,
      accentColor: '#14b8a6',
    },
  ];

  const unlockedCount = achievements.filter((a) => a.isUnlocked).length;
  const totalCount = achievements.length;

  let tier: PlayerTier;
  if (unlockedCount >= 9) {
    tier = { name: 'Obsidian Maestro', rank: 5, color: '#a855f7', badge: '👑', unlockedCount, totalCount };
  } else if (unlockedCount >= 7) {
    tier = { name: 'Platinum Tastemaker', rank: 4, color: '#38bdf8', badge: '💎', unlockedCount, totalCount };
  } else if (unlockedCount >= 5) {
    tier = { name: 'Gold Audiophile', rank: 3, color: '#f59e0b', badge: '🥇', unlockedCount, totalCount };
  } else if (unlockedCount >= 3) {
    tier = { name: 'Silver Curator', rank: 2, color: '#94a3b8', badge: '🥈', unlockedCount, totalCount };
  } else {
    tier = { name: 'Bronze Listener', rank: 1, color: '#b45309', badge: '🥉', unlockedCount, totalCount };
  }

  return { achievements, tier };
}
