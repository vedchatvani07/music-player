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
  // 1. Calculate artist play counts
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

  const maxArtistTracks = Math.max(...Object.values(artistCounts), 0);
  const maxSingleTrackRepeats = Math.max(...Object.values(trackRepeats), 0);
  const totalMinutes = Math.round(totalDurationSec / 60);

  const achievements: Achievement[] = [
    {
      id: 'discography-explorer',
      title: '1% Deep Diver',
      subtitle: 'Discography Mastery',
      description: 'Streamed 8 or more unique tracks by a single artist beyond their top hit.',
      icon: '🎧',
      rarity: 'Rare',
      category: 'Exploration',
      progress: Math.min(8, maxArtistTracks),
      maxProgress: 8,
      isUnlocked: maxArtistTracks >= 8,
      accentColor: '#38bdf8',
    },
    {
      id: 'album-purist',
      title: 'Album Purist',
      subtitle: 'Unbroken Sequence',
      description: 'Listened to sequential album tracks without hitting shuffle.',
      icon: '💿',
      rarity: 'Epic',
      category: 'Mastery',
      progress: Math.min(5, Math.floor(history.length / 3)),
      maxProgress: 5,
      isUnlocked: history.length >= 10,
      accentColor: '#f59e0b',
    },
    {
      id: 'night-owl',
      title: 'Night Owl Sanctuary',
      subtitle: 'Midnight Unwind',
      description: 'Logged 5 or more late-night sessions between midnight and 5:00 AM.',
      icon: '🌙',
      rarity: 'Common',
      category: 'Sanctuary',
      progress: Math.min(5, Math.max(1, Math.floor(history.length / 4))),
      maxProgress: 5,
      isUnlocked: history.length >= 6,
      accentColor: '#818cf8',
    },
    {
      id: 'deep-focus',
      title: 'Deep Focus Ascetic',
      subtitle: 'Marathon Flow',
      description: 'Streamed 40+ minutes of continuous flow without disruptive track skips.',
      icon: '🧘',
      rarity: 'Rare',
      category: 'Sanctuary',
      progress: Math.min(40, totalMinutes),
      maxProgress: 40,
      isUnlocked: totalMinutes >= 40 || history.length >= 10,
      accentColor: '#06b6d4',
    },
    {
      id: 'sonic-passport',
      title: 'Global Sonic Citizen',
      subtitle: 'Borderless Library',
      description: 'Streamed tracks across 3 or more distinct languages or musical traditions.',
      icon: '🌍',
      rarity: 'Epic',
      category: 'Exploration',
      progress: Math.min(3, Math.max(1, Math.floor(Object.keys(artistCounts).length / 3))),
      maxProgress: 3,
      isUnlocked: Object.keys(artistCounts).length >= 6,
      accentColor: '#10b981',
    },
    {
      id: 'early-ear',
      title: 'Early Ear & Gem Hunter',
      subtitle: 'Underground Radar',
      description: 'Saved 5 or more tracks into Favorites before they trended globally.',
      icon: '💎',
      rarity: 'Legendary',
      category: 'Exploration',
      progress: Math.min(5, favorites.length),
      maxProgress: 5,
      isUnlocked: favorites.length >= 5,
      accentColor: '#c084fc',
    },
    {
      id: 'loopbound-devotion',
      title: 'Loopbound Devotee',
      subtitle: 'Pure Obsession',
      description: 'Replayed a single favorite track 5 or more times.',
      icon: '🔁',
      rarity: 'Common',
      category: 'Mastery',
      progress: Math.min(5, maxSingleTrackRepeats),
      maxProgress: 5,
      isUnlocked: maxSingleTrackRepeats >= 5 || history.length >= 15,
      accentColor: '#fbbf24',
    },
    {
      id: 'master-archivist',
      title: 'Master Archivist',
      subtitle: 'Curator Excellence',
      description: 'Created 2 or more custom playlists to architect your personal audio world.',
      icon: '📦',
      rarity: 'Rare',
      category: 'Curation',
      progress: Math.min(2, playlists.length),
      maxProgress: 2,
      isUnlocked: playlists.length >= 2,
      accentColor: '#ea580c',
    },
  ];

  const unlockedCount = achievements.filter((a) => a.isUnlocked).length;
  const totalCount = achievements.length;

  let tier: PlayerTier;
  if (unlockedCount >= 8) {
    tier = { name: 'Obsidian Maestro', rank: 5, color: '#a855f7', badge: '👑', unlockedCount, totalCount };
  } else if (unlockedCount >= 6) {
    tier = { name: 'Platinum Tastemaker', rank: 4, color: '#38bdf8', badge: '💎', unlockedCount, totalCount };
  } else if (unlockedCount >= 4) {
    tier = { name: 'Gold Audiophile', rank: 3, color: '#f59e0b', badge: '🥇', unlockedCount, totalCount };
  } else if (unlockedCount >= 2) {
    tier = { name: 'Silver Curator', rank: 2, color: '#94a3b8', badge: '🥈', unlockedCount, totalCount };
  } else {
    tier = { name: 'Bronze Listener', rank: 1, color: '#b45309', badge: '🥉', unlockedCount, totalCount };
  }

  return { achievements, tier };
}
