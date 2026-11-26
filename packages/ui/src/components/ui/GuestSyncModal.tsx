import React, { useState } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { Cloud, Loader2, Music2, Heart } from 'lucide-react';
import { toast } from 'sonner';
import api from '../../lib/api';
import { sqliteGetPlaylists, sqliteGetFavorites, isTauriEnvironment } from '../../lib/sqliteBridge';
import { useQueryClient } from '@tanstack/react-query';

interface GuestSyncModalProps {
  isOpen: boolean;
  onClose: () => void;
  onSuccess: () => void;
}

export function GuestSyncModal({ isOpen, onClose, onSuccess }: GuestSyncModalProps) {
  const [isSyncing, setIsSyncing] = useState(false);
  const queryClient = useQueryClient();

  const handleSync = async () => {
    setIsSyncing(true);
    try {
      if (isTauriEnvironment()) {
        const localPlaylists = await sqliteGetPlaylists();
        const localFavorites = await sqliteGetFavorites();
        let syncedCount = 0;

        // Sync Favorites
        if (localFavorites && localFavorites.length > 0) {
          for (const track of localFavorites) {
            try {
              await api.post('/favorites', track);
            } catch (e) {
              console.warn('Failed to sync favorite', track.title);
            }
          }
          syncedCount += localFavorites.length;
        }

        // Sync Playlists
        if (localPlaylists && localPlaylists.length > 0) {
          for (const pl of localPlaylists) {
            try {
              // 1. Create playlist on backend
              const res = await api.post('/playlists', {
                name: pl.name,
                description: pl.description || '',
                coverImage: pl.coverImage || ''
              });
              
              const newPlaylistId = res.data?.data?._id || res.data?.data?.id;
              
              if (newPlaylistId) {
                // 2. Fetch tracks for this playlist from sqlite
                const tracks = pl.tracks || [];
                if (tracks && tracks.length > 0) {
                  // 3. Put tracks to backend
                  await api.put(`/playlists/${newPlaylistId}`, {
                    name: pl.name,
                    description: pl.description || '',
                    coverImage: pl.coverImage || '',
                    tracks: tracks
                  });
                }
              }
              syncedCount += 1;
            } catch (e) {
              console.warn('Failed to sync playlist', pl.name);
            }
          }
        }
        
        try {
          const { GDriveSyncEngine } = await import('../../lib/gdriveSync');
          await GDriveSyncEngine.uploadToDrive();
        } catch (syncErr) {
          console.debug('Drive sync during guest migration:', syncErr);
        }

        toast.success(`Successfully synced your guest data & listening history to your account!`);
      }
      queryClient.invalidateQueries({ queryKey: ['playlists'] });
      queryClient.invalidateQueries({ queryKey: ['favorites'] });
      onSuccess();
    } catch (e: any) {
      toast.error(e.message || 'Error syncing guest data');
      onSuccess(); // Still proceed
    } finally {
      setIsSyncing(false);
    }
  };

  return (
    <AnimatePresence>
      {isOpen && (
        <div className="fixed inset-0 z-[100] flex items-center justify-center p-4">
          <motion.div
            initial={{ opacity: 0 }}
            animate={{ opacity: 1 }}
            exit={{ opacity: 0 }}
            onClick={isSyncing ? undefined : onClose}
            className="absolute inset-0 bg-black/60 backdrop-blur-sm"
          />
          <motion.div
            initial={{ opacity: 0, scale: 0.95, y: 20 }}
            animate={{ opacity: 1, scale: 1, y: 0 }}
            exit={{ opacity: 0, scale: 0.95, y: 20 }}
            className="relative w-full max-w-md bg-zinc-950 border border-white/10 rounded-2xl shadow-2xl overflow-hidden p-6 text-center"
          >
            <div className="w-16 h-16 rounded-full bg-blue-500/20 border border-blue-500/30 flex items-center justify-center mx-auto mb-4">
              <Cloud className="w-8 h-8 text-blue-400" />
            </div>
            
            <h2 className="text-xl font-bold text-white mb-2">Sync Guest Data?</h2>
            <p className="text-sm text-zinc-400 mb-6">
              We found playlists and favorites you saved while playing as a Guest. 
              Would you like to sync them to your new account?
            </p>

            <div className="flex flex-col gap-3">
              <button
                onClick={handleSync}
                disabled={isSyncing}
                className="w-full py-3 rounded-xl bg-blue-600 hover:bg-blue-500 text-white font-bold transition-colors disabled:opacity-50 flex items-center justify-center gap-2"
              >
                {isSyncing ? <Loader2 className="w-5 h-5 animate-spin" /> : 'Yes, Sync to my account'}
              </button>
              <button
                onClick={onSuccess}
                disabled={isSyncing}
                className="w-full py-3 rounded-xl bg-white/5 hover:bg-white/10 text-white font-semibold transition-colors disabled:opacity-50"
              >
                No, discard guest data
              </button>
            </div>
          </motion.div>
        </div>
      )}
    </AnimatePresence>
  );
}
