'use client';

import React, { useState, useMemo } from 'react';
import { usePlaylists, useFavorites } from '@/hooks/queries';
import { Library, Plus, Heart, DownloadCloud, Link as LinkIcon, Search, Disc3, UserCheck } from 'lucide-react';
import { useUIStore } from '@/store/useUIStore';
import { PlaylistCover } from '@/components/ui/PlaylistCover';
import { PlaylistMenu } from '@/components/ui/PlaylistMenu';
import { AlbumCard } from '@/components/ui/AlbumCard';
import Link from 'next/link';
import { useOfflineSync } from '@/hooks/useOfflineSync';
import { ImportPlaylistModal } from '@/components/ui/ImportPlaylistModal';

export default function LibraryPage() {
  const { data: playlists, isLoading } = usePlaylists();
  const { data: favorites } = useFavorites();
  const { 
    openPlaylistModal, 
    followedArtists, 
    savedAlbums, 
    toggleFollowArtist, 
    toggleSaveAlbum 
  } = useUIStore();
  const { downloadedTracks } = useOfflineSync();

  const [activeTab, setActiveTab] = useState<'all' | 'playlists' | 'albums' | 'artists'>('all');
  const [searchQuery, setSearchQuery] = useState('');
  const [isImportModalOpen, setIsImportModalOpen] = useState(false);

  const downloadedTracksList = Object.values(downloadedTracks);
  const qLower = searchQuery.toLowerCase().trim();

  const filteredPlaylists = useMemo(() => {
    if (!playlists) return [];
    if (!qLower) return playlists;
    return playlists.filter((p: any) => (p.name || '').toLowerCase().includes(qLower));
  }, [playlists, qLower]);

  const filteredAlbums = useMemo(() => {
    if (!qLower) return savedAlbums;
    return savedAlbums.filter(
      (a) =>
        (a.title || '').toLowerCase().includes(qLower) ||
        (a.artist || '').toLowerCase().includes(qLower)
    );
  }, [savedAlbums, qLower]);

  const filteredArtists = useMemo(() => {
    if (!qLower) return followedArtists;
    return followedArtists.filter((a) => (a.name || '').toLowerCase().includes(qLower));
  }, [followedArtists, qLower]);

  const showFavorites = !qLower || 'favorites'.includes(qLower) || 'liked songs'.includes(qLower);
  const showDownloaded = !qLower || 'downloaded'.includes(qLower) || 'offline'.includes(qLower);

  const totalPlaylistsCount = (playlists?.length || 0) + 2;

  return (
    <div className="p-6 sm:p-8 pb-32 max-w-7xl mx-auto space-y-6">
      {/* Top Header */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
        <div>
          <h1 className="text-3xl font-bold text-white tracking-tight">Your Library</h1>
          <p className="text-xs text-zinc-400 mt-1">Playlists, saved albums, and followed artists</p>
        </div>
        <div className="flex items-center gap-3">
          <button 
            onClick={() => setIsImportModalOpen(true)}
            className="flex items-center gap-2 px-4 py-2 bg-white/10 text-white font-semibold rounded-full hover:bg-white/20 transition-all text-xs shadow-lg"
          >
            <LinkIcon className="w-4 h-4" />
            Import
          </button>
          <button 
            onClick={() => openPlaylistModal()}
            className="flex items-center gap-2 px-4 py-2 bg-primary text-black font-semibold rounded-full hover:bg-accent transition-all text-xs shadow-lg"
          >
            <Plus className="w-4 h-4" />
            Create Playlist
          </button>
        </div>
      </div>

      {/* Filter Tabs & Search Bar */}
      <div className="flex flex-col md:flex-row items-stretch md:items-center justify-between gap-4 pt-1 border-b border-white/5 pb-4">
        <div className="flex items-center gap-2 overflow-x-auto no-scrollbar">
          {[
            { key: 'all', label: 'All' },
            { key: 'playlists', label: `Playlists (${totalPlaylistsCount})` },
            { key: 'albums', label: `Albums (${savedAlbums.length})` },
            { key: 'artists', label: `Artists (${followedArtists.length})` },
          ].map((tab) => (
            <button
              key={tab.key}
              onClick={() => setActiveTab(tab.key as any)}
              className={`px-4 py-1.5 rounded-full text-xs font-semibold whitespace-nowrap transition-all cursor-pointer ${
                activeTab === tab.key
                  ? 'bg-primary text-zinc-950 font-bold shadow-md shadow-primary/20'
                  : 'bg-white/5 hover:bg-white/10 text-zinc-300 hover:text-white border border-white/5'
              }`}
            >
              {tab.label}
            </button>
          ))}
        </div>

        <div className="relative max-w-xs w-full">
          <Search className="w-4 h-4 absolute left-3 top-1/2 -translate-y-1/2 text-zinc-400 pointer-events-none" />
          <input
            type="text"
            placeholder="Search Your Library..."
            value={searchQuery}
            onChange={(e) => setSearchQuery(e.target.value)}
            className="w-full bg-white/5 hover:bg-white/10 focus:bg-white/10 border border-white/10 focus:border-primary/50 text-white placeholder-zinc-500 rounded-full pl-9 pr-8 py-1.5 text-xs outline-none transition-all"
          />
          {searchQuery && (
            <button
              onClick={() => setSearchQuery('')}
              className="absolute right-2.5 top-1/2 -translate-y-1/2 text-zinc-400 hover:text-white text-xs cursor-pointer"
            >
              ×
            </button>
          )}
        </div>
      </div>

      {isLoading ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-6">
          {[1, 2, 3, 4, 5].map((i) => (
            <div key={i} className="aspect-square bg-white/5 animate-pulse rounded-xl" />
          ))}
        </div>
      ) : (
        <div className="space-y-10">
          {/* ── Playlists & Mixes ── */}
          {(activeTab === 'all' || activeTab === 'playlists') && (
            <div className="space-y-4">
              {activeTab === 'all' && (
                <div className="flex items-center justify-between">
                  <h2 className="text-xl font-bold text-white tracking-tight">Playlists & Mixes</h2>
                </div>
              )}
              <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-6">
                {/* Favorites Card */}
                {showFavorites && (
                  <Link href="/favorites">
                    <div className="group relative bg-white/5 border border-white/10 rounded-xl overflow-hidden p-3.5 hover:bg-white/10 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-lg">
                      <div className="absolute top-5 right-5 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={favorites || []} 
                          playlistName="Favorites" 
                          playlistId="favorites" 
                          type="favorites" 
                        />
                      </div>
                      <div className="w-full aspect-square mb-3 rounded-lg shadow-md bg-gradient-to-br from-pink-600 via-purple-600 to-primary flex items-center justify-center group-hover:scale-105 transition-transform">
                        <Heart className="w-12 h-12 text-white drop-shadow-md fill-white" />
                      </div>
                      <h3 className="font-semibold text-sm text-white truncate group-hover:text-primary transition-colors">
                        Favorites
                      </h3>
                      <p className="text-xs text-muted-foreground mt-0.5">
                        {favorites?.length || 0} track{favorites?.length !== 1 ? 's' : ''}
                      </p>
                    </div>
                  </Link>
                )}

                {/* Downloaded Tracks Card */}
                {showDownloaded && (
                  <Link href="/library/downloaded">
                    <div className="group relative bg-white/5 border border-white/10 rounded-xl overflow-hidden p-3.5 hover:bg-white/10 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-lg">
                      <div className="absolute top-5 right-5 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={downloadedTracksList as any[]} 
                          playlistName="Downloaded" 
                          playlistId="downloaded" 
                          type="playlist" 
                        />
                      </div>
                      <div className="w-full aspect-square mb-3 rounded-lg shadow-md bg-gradient-to-br from-cyan-600 via-blue-600 to-indigo-600 flex items-center justify-center group-hover:scale-105 transition-transform">
                        <DownloadCloud className="w-12 h-12 text-white drop-shadow-md" />
                      </div>
                      <h3 className="font-semibold text-sm text-white truncate group-hover:text-primary transition-colors">
                        Downloaded
                      </h3>
                      <p className="text-xs text-muted-foreground mt-0.5">
                        {downloadedTracksList.length} track{downloadedTracksList.length !== 1 ? 's' : ''}
                      </p>
                    </div>
                  </Link>
                )}

                {/* User Playlists */}
                {filteredPlaylists?.map((playlist: any) => (
                  <Link key={playlist._id || playlist.id} href={`/library/${playlist._id || playlist.id}`}>
                    <div className="group relative bg-white/5 border border-white/10 rounded-xl overflow-hidden p-3.5 hover:bg-white/10 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-lg">
                      <div className="absolute top-5 right-5 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                        <PlaylistMenu 
                          tracks={playlist.tracks || []} 
                          playlistName={playlist.name} 
                          playlistId={playlist._id || playlist.id} 
                          type="playlist" 
                        />
                      </div>
                      <PlaylistCover tracks={playlist.tracks || []} className="w-full mb-3 rounded-lg shadow-md group-hover:scale-105 transition-transform" />
                      <h3 className="font-semibold text-sm text-white truncate group-hover:text-primary transition-colors">
                        {playlist.name}
                      </h3>
                      <p className="text-xs text-muted-foreground mt-0.5">
                        {playlist.tracks?.length || 0} track{playlist.tracks?.length !== 1 ? 's' : ''}
                      </p>
                    </div>
                  </Link>
                ))}
              </div>
            </div>
          )}

          {/* ── Saved Albums ── */}
          {(activeTab === 'all' || activeTab === 'albums') && (
            <div className="space-y-4">
              <div className="flex items-center justify-between">
                <h2 className="text-xl font-bold text-white tracking-tight">Saved Albums ({filteredAlbums.length})</h2>
              </div>
              {filteredAlbums.length === 0 ? (
                <div className="p-12 text-center rounded-2xl bg-white/[0.02] border border-white/5 space-y-3">
                  <Disc3 className="w-12 h-12 text-zinc-600 mx-auto" />
                  <h3 className="text-base font-bold text-white">No saved albums</h3>
                  <p className="text-xs text-zinc-400 max-w-sm mx-auto">
                    {qLower 
                      ? 'No albums match your search query.' 
                      : 'Tap the Heart button on any album to save it directly to Your Library.'}
                  </p>
                </div>
              ) : (
                <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-6">
                  {filteredAlbums.map((album) => (
                    <AlbumCard
                      key={album.id}
                      album={{
                        id: album.id,
                        title: album.title,
                        artist: album.artist,
                        thumbnail: album.thumbnail,
                        year: album.year,
                        type: 'album',
                      }}
                    />
                  ))}
                </div>
              )}
            </div>
          )}

          {/* ── Followed Artists ── */}
          {(activeTab === 'all' || activeTab === 'artists') && (
            <div className="space-y-4">
              <div className="flex items-center justify-between">
                <h2 className="text-xl font-bold text-white tracking-tight">Followed Artists ({filteredArtists.length})</h2>
              </div>
              {filteredArtists.length === 0 ? (
                <div className="p-12 text-center rounded-2xl bg-white/[0.02] border border-white/5 space-y-3">
                  <UserCheck className="w-12 h-12 text-zinc-600 mx-auto" />
                  <h3 className="text-base font-bold text-white">No followed artists</h3>
                  <p className="text-xs text-zinc-400 max-w-sm mx-auto">
                    {qLower 
                      ? 'No artists match your search query.' 
                      : 'Visit any artist page and tap Follow to keep track of their releases here.'}
                  </p>
                </div>
              ) : (
                <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 xl:grid-cols-6 gap-6">
                  {filteredArtists.map((artist) => (
                    <div 
                      key={artist.name} 
                      className="group relative flex flex-col items-center p-4 rounded-2xl bg-white/[0.03] hover:bg-white/[0.08] border border-white/5 hover:border-primary/40 transition-all duration-300 text-center shadow-lg"
                    >
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          e.preventDefault();
                          toggleFollowArtist(artist);
                        }}
                        className="absolute top-3 right-3 z-20 w-7 h-7 rounded-full bg-black/60 hover:bg-black/80 flex items-center justify-center opacity-0 group-hover:opacity-100 transition-opacity text-primary cursor-pointer"
                        title="Unfollow artist"
                      >
                        <Heart className="w-3.5 h-3.5 fill-current" />
                      </button>
                      <Link href={`/artist/${encodeURIComponent(artist.name)}`} className="w-full flex flex-col items-center">
                        <div className="relative w-28 h-28 sm:w-32 sm:h-32 mb-3 rounded-full overflow-hidden border-2 border-white/10 group-hover:border-primary/80 transition-all duration-300 shadow-xl group-hover:scale-105 bg-zinc-900">
                          {artist.thumbnail ? (
                            <img src={artist.thumbnail} alt={artist.name} className="w-full h-full object-cover" />
                          ) : (
                            <div className="w-full h-full flex items-center justify-center">
                              <UserCheck className="w-10 h-10 text-zinc-500" />
                            </div>
                          )}
                        </div>
                        <h3 className="font-bold text-white text-sm truncate group-hover:text-primary transition-colors w-full px-1">
                          {artist.name}
                        </h3>
                        <p className="text-xs text-zinc-400 mt-0.5 truncate w-full px-1">
                          {artist.subscribers || 'Followed Artist'}
                        </p>
                      </Link>
                    </div>
                  ))}
                </div>
              )}
            </div>
          )}
        </div>
      )}

      <ImportPlaylistModal 
        isOpen={isImportModalOpen} 
        onClose={() => setIsImportModalOpen(false)} 
      />
    </div>
  );
}
