'use client';

import { useEffect, useState } from 'react';
import { Sidebar } from './Sidebar';
import { Header } from './Header';
import { PlayerBar } from './PlayerBar';
import { PlaylistModal } from '../ui/PlaylistModal';
import { QueueDrawer } from '../ui/QueueDrawer';
import { useUIStore } from '@/store/useUIStore';
import { usePlayerStore } from '@/store/usePlayerStore';
import { useAutoplayObserver } from '@/hooks/useAutoplay';
import { useMediaSession } from '@/hooks/useMediaSession';
import api from '@/lib/api';

export function MainLayout({ children }: { children: React.ReactNode }) {
  const { isPlaylistModalOpen, closePlaylistModal, playlistModalTrack } = useUIStore();
  const { currentTrack, setCurrentTrack, setIsPlaying } = usePlayerStore();

  // Run infinite autoplay observer in the background
  useAutoplayObserver();

  // Connect Windows 10/11 physical media keys and lockscreen/taskbar flyout
  useMediaSession();

  useEffect(() => {
    if (!currentTrack) {
      api.get('/history').then(res => {
        const history = res.data?.data;
        if (history && history.length > 0) {
          // Initialize with the last played track but keep it paused
          usePlayerStore.setState({ currentTrack: history[0], isPlaying: false });
        }
      }).catch(() => {
        // Startup or unauthenticated check - ignore safely
      });
    }
  }, []);


  const [flyingDisc, setFlyingDisc] = useState<{ id: number; x: number; y: number; art: string } | null>(null);

  useEffect(() => {
    const onFly = (ev: any) => {
      if (!ev.detail) return;
      setFlyingDisc({ id: Date.now(), x: ev.detail.x, y: ev.detail.y, art: ev.detail.art });
      setTimeout(() => setFlyingDisc(null), 550);
    };
    window.addEventListener('melo_fly_to_queue', onFly);
    return () => window.removeEventListener('melo_fly_to_queue', onFly);
  }, []);

  return (
    <div className="h-screen w-full flex bg-background text-foreground overflow-hidden">
      <Sidebar />
      <div className="flex-1 flex flex-col min-w-0 relative h-full">
        <div
          className="absolute top-0 left-1/2 -translate-x-1/2 w-[800px] h-[500px] rounded-full pointer-events-none"
          style={{
            background: 'radial-gradient(ellipse at center, var(--primary-glow-subtle, rgba(245, 158, 11, 0.12)) 0%, transparent 70%)',
            contain: 'strict',
          }}
        />
        
        <Header />
        <div className="flex-1 overflow-y-auto z-10 min-w-0 transform-gpu will-change-scroll">
          {children}
        </div>
        {flyingDisc && (
          <div
            key={flyingDisc.id}
            className="fixed z-[9999] w-9 h-9 rounded-full overflow-hidden border-2 border-primary shadow-xl pointer-events-none"
            style={{
              left: 0,
              top: 0,
              transform: `translate3d(${flyingDisc.x - 18}px, ${flyingDisc.y - 18}px, 0) scale(1)`,
              animation: 'melo-fly-queue 0.52s cubic-bezier(0.22, 1, 0.36, 1) forwards',
            }}
          >
            {flyingDisc.art ? (
              <img src={flyingDisc.art} alt="" className="w-full h-full object-cover" />
            ) : (
              <div className="w-full h-full bg-primary" />
            )}
          </div>
        )}
        <PlayerBar />
      </div>

      <PlaylistModal 
        isOpen={isPlaylistModalOpen} 
        onClose={closePlaylistModal} 
        track={playlistModalTrack} 
      />
      <QueueDrawer />
    </div>
  );
}
