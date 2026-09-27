import React, { useState } from 'react';
import { 
  usePlaylists, 
  useFavorites, 
  useUIStore, 
  useOfflineSync,
  ImportPlaylistModal,
  PlaylistCover,
  PlaylistMenu,
  Link
} from '@melo/ui';
import { Plus, Heart, DownloadCloud, Link as LinkIcon, Cloud } from 'lucide-react';
import { motion } from 'framer-motion';

export function LibraryPage() {
  const { data: playlists, isLoading } = usePlaylists();
  const { data: favorites } = useFavorites();
  const { openPlaylistModal } = useUIStore();
  const { downloadedTracks } = useOfflineSync();
  const [isImportModalOpen, setIsImportModalOpen] = useState(false);

  const downloadedTracksList = Object.values(downloadedTracks);

  return (
    <motion.div 
      initial={{ opacity: 0, y: 15 }} 
      animate={{ opacity: 1, y: 0 }} 
      exit={{ opacity: 0 }} 
      transition={{ duration: 0.25 }}
      className="p-6 sm:p-10 pb-36 max-w-7xl mx-auto space-y-8 select-none"
    >
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-4">
        <div>
          <h1 className="text-3xl sm:text-4xl font-black text-white tracking-tight">Your Library</h1>
          <p className="text-xs text-zinc-400 mt-1">Playlists, collections, and imported libraries</p>
        </div>
        <div className="flex items-center gap-3">
          <button 
            onClick={() => setIsImportModalOpen(true)}
            className="flex items-center gap-2 px-4 py-2 bg-white/10 text-white font-semibold rounded-full hover:bg-white/20 transition-all text-xs active:scale-95 cursor-pointer shadow-md"
          >
            <LinkIcon className="w-4 h-4" />
            <span>Import</span>
          </button>
          <button 
            onClick={() => openPlaylistModal()}
            className="flex items-center gap-2 px-5 py-2 bg-primary text-white font-semibold rounded-full hover:bg-accent transition-all text-xs active:scale-95 cursor-pointer shadow-lg shadow-primary/25"
          >
            <Plus className="w-4 h-4" />
            <span>Create Playlist</span>
          </button>
        </div>
      </div>

      {isLoading ? (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-6">
          {[1, 2, 3, 4, 5].map((i) => (
            <div key={i} className="aspect-square bg-white/5 animate-pulse rounded-2xl" />
          ))}
        </div>
      ) : (
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5 gap-6">
          {/* Favorites Card */}
          <Link href="/favorites">
            <div className="group relative bg-zinc-900/90 border border-white/10 rounded-2xl overflow-hidden p-4 hover:border-amber-500/40 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-xl hover:shadow-2xl">
              <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                <PlaylistMenu 
                  tracks={favorites || []} 
                  playlistName="Favorites" 
                  playlistId="favorites" 
                  type="favorites" 
                />
              </div>
              <div className="aspect-square w-full rounded-xl bg-gradient-to-br from-amber-500 to-rose-600 flex items-center justify-center mb-3 shadow-lg group-hover:scale-105 transition-transform duration-300">
                <Heart className="w-12 h-12 text-white fill-current drop-shadow-md" />
              </div>
              <h3 className="font-bold text-white text-base truncate group-hover:text-primary transition-colors">Favorites</h3>
              <p className="text-xs text-zinc-400 mt-0.5">{favorites?.length || 0} track{favorites?.length !== 1 ? 's' : ''}</p>
            </div>
          </Link>

          {/* Downloaded Tracks Card */}
          <Link href="/library/downloaded">
            <div className="group relative bg-gradient-to-br from-cyan-900/40 via-blue-900/30 to-slate-950/40 border border-cyan-500/20 rounded-2xl overflow-hidden p-4 hover:border-cyan-500/40 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-xl hover:shadow-2xl">
              <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                <PlaylistMenu 
                  tracks={downloadedTracksList as any[]} 
                  playlistName="Downloaded" 
                  playlistId="downloaded" 
                  type="playlist" 
                />
              </div>
              <div className="aspect-square w-full rounded-xl bg-gradient-to-br from-cyan-600 via-blue-600 to-slate-700 flex items-center justify-center mb-3 shadow-lg group-hover:scale-105 transition-transform duration-300">
                <DownloadCloud className="w-12 h-12 text-white drop-shadow-md" />
              </div>
              <h3 className="font-bold text-white text-base truncate group-hover:text-cyan-300 transition-colors">Downloaded</h3>
              <p className="text-xs text-zinc-400 mt-0.5">{downloadedTracksList.length} track{downloadedTracksList.length !== 1 ? 's' : ''}</p>
            </div>
          </Link>

          {/* User Playlists */}
          {playlists && playlists.map((playlist: any) => (
            <Link key={playlist._id || playlist.id} href={`/library/${playlist._id || playlist.id}`}>
              <div className="group relative bg-white/5 border border-white/10 rounded-2xl overflow-hidden p-4 hover:bg-white/10 hover:border-white/20 transition-all duration-300 cursor-pointer flex flex-col h-full shadow-lg">
                <div className="absolute top-4 right-4 z-20 opacity-0 group-hover:opacity-100 transition-opacity">
                  <PlaylistMenu 
                    tracks={playlist.tracks || []} 
                    playlistName={playlist.name} 
                    playlistId={playlist._id || playlist.id} 
                    type="playlist" 
                  />
                </div>
                <div className="w-full mb-3 rounded-xl overflow-hidden shadow-md group-hover:scale-105 transition-transform duration-300">
                  <PlaylistCover tracks={playlist.tracks || []} className="w-full" />
                </div>
                <h3 className="font-bold text-white text-base truncate group-hover:text-primary transition-colors">{playlist.name}</h3>
                <p className="text-xs text-zinc-400 mt-0.5">{playlist.tracks?.length || 0} track{playlist.tracks?.length !== 1 ? 's' : ''}</p>
              </div>
            </Link>
          ))}
        </div>
      )}

      <ImportPlaylistModal 
        isOpen={isImportModalOpen}
        onClose={() => setIsImportModalOpen(false)}
      />
    </motion.div>
  );
}

