/* Hallmark · genre: atmospheric · macrostructure: Modal · design-system: design.md · designed-as-app */
'use client';

import React, { useState, useRef, useEffect } from 'react';
import { createPortal } from 'react-dom';
import { motion } from 'framer-motion';
import {
  Users,
  Radio,
  Copy,
  Check,
  Crown,
  Music,
  X,
  Play,
  Pause,
  SkipBack,
  SkipForward,
  LogOut,
  Shield,
  ListMusic,
  ChevronUp,
  ChevronDown,
  Trash2,
  QrCode,
} from 'lucide-react';
import { QrCodeCard } from '../social/QrCodeCard';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useUIStore } from '../../store/useUIStore';
import {
  useAudioPlayer,
  useAudioStateStore,
  getCurrentAudioTime,
  getAudioDuration,
} from '../../hooks/useAudioPlayer';
import { THEME_PALETTES, colorToRgba } from '../../lib/themePalettes';
import { useCoverColors } from '../../hooks/useCoverColors';
import { listenTogetherRelay } from '../../lib/listenTogetherRelay';
import { EqualizerBars } from '../ui/EqualizerBars';
import { toast } from 'sonner';

function formatClock(sec: number): string {
  if (!Number.isFinite(sec) || sec < 0) return '0:00';
  const total = Math.floor(sec);
  const m = Math.floor(total / 60);
  const s = total % 60;
  return `${m}:${s.toString().padStart(2, '0')}`;
}

export function ListenTogetherModal() {
  const {
    isOpen,
    closeModal,
    isInRoom,
    roomCode,
    isHost,
    userName,
    setUserName,
    members,
    jamQueue,
    jamAutoplay,
    setJamAutoplay,
    allowGuestControl,
    controlMode,
    setAllowGuestControl,
    isConnecting,
    currentTime: remoteRoomTime,
    currentTrack: remoteJamTrack,
  } = useListenTogetherStore();

  const { currentTrack, isPlaying, nextTrack, playPrevious } = usePlayerStore();
  const { togglePlay, seek } = useAudioPlayer();
  const storeCurrentTime = useAudioStateStore((s) => s.currentTime);
  const audioDuration = useAudioStateStore((s) => s.duration);
  const { themePalette, backgroundStyle } = useUIStore();

  const coverColors = useCoverColors(currentTrack?.albumArt || '');
  const currentPalette = THEME_PALETTES[themePalette] || THEME_PALETTES.chameleon;

  let themeAccent = currentPalette.accent;
  if (themePalette === 'chameleon') {
    themeAccent = coverColors?.[0] || '#38bdf8';
  }

  const isMatte = backgroundStyle === 'matte' || themePalette === 'minimal';
  const canControlRoom = isHost || allowGuestControl || controlMode === 'shared';

  const [activeTab, setActiveTab] = useState<'create' | 'join'>('create');
  const [inputCode, setInputCode] = useState('');
  const [copiedCode, setCopiedCode] = useState(false);
  const [showQrCode, setShowQrCode] = useState(false);
  const [isProcessing, setIsProcessing] = useState(false);
  const [liveAudioTime, setLiveAudioTime] = useState(0);
  const [liveAudioDuration, setLiveAudioDuration] = useState(0);
  const joinCodeInputRef = useRef<HTMLInputElement | null>(null);

  useEffect(() => {
    if (isOpen && !isInRoom && activeTab === 'join') {
      const id = setTimeout(() => {
        joinCodeInputRef.current?.focus();
      }, 40);
      return () => clearTimeout(id);
    }
  }, [isOpen, isInRoom, activeTab]);

  useEffect(() => {
    if (!isOpen || !isInRoom) {
      return;
    }

    const sampleProgress = () => {
      const liveTime = getCurrentAudioTime();
      const liveDur = getAudioDuration();
      setLiveAudioTime(Number.isFinite(liveTime) && liveTime >= 0 ? liveTime : 0);
      if (Number.isFinite(liveDur) && liveDur > 0) {
        setLiveAudioDuration(liveDur);
      }
    };

    sampleProgress();
    const timer = setInterval(sampleProgress, 250);
    return () => clearInterval(timer);
  }, [isOpen, isInRoom, currentTrack?.providerTrackId, currentTrack?.id]);

  if (!isOpen || typeof document === 'undefined') return null;

  const localTime = liveAudioTime > 0 ? liveAudioTime : storeCurrentTime;
  const displayCurrentTime = localTime > 0 ? localTime : remoteRoomTime || 0;
  const durationSec =
    liveAudioDuration > 0
      ? liveAudioDuration
      : audioDuration > 0
      ? audioDuration
      : currentTrack?.duration || remoteJamTrack?.duration || 0;
  const progressPct =
    durationSec > 0 ? Math.min(100, Math.max(0, (displayCurrentTime / durationSec) * 100)) : 0;

  const handleCreate = async () => {
    setIsProcessing(true);
    const effectiveUserName = userName.trim() || 'Listener';
    try {
      const code = await listenTogetherRelay.createRoom(
        effectiveUserName,
        currentTrack
          ? {
              id: currentTrack.providerTrackId,
              title: currentTrack.title,
              artist: currentTrack.artist,
              albumArt: currentTrack.albumArt,
              duration: currentTrack.duration,
              provider: currentTrack.provider,
              audioUrl: currentTrack.audioUrl,
            }
          : null,
        allowGuestControl,
      );
      if (code) {
        toast.success(`Room ${code} created! Share with your friends.`);
      }
    } finally {
      setIsProcessing(false);
    }
  };

  const joinWithCode = async (rawCode: string) => {
    const cleanCode = rawCode.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 6);
    if (!cleanCode) {
      toast.error('Please enter a 6-character room code');
      return;
    }
    setIsProcessing(true);
    const effectiveUserName = userName.trim() || 'Listener';
    try {
      const ok = await listenTogetherRelay.joinRoom(cleanCode, effectiveUserName);
      if (ok) {
        setInputCode('');
      }
    } finally {
      setIsProcessing(false);
    }
  };

  const handleJoin = async () => {
    await joinWithCode(inputCode);
  };

  const handleCopyCode = () => {
    if (!roomCode) return;
    navigator.clipboard.writeText(roomCode);
    setCopiedCode(true);
    toast.success('Room code copied to clipboard!');
    setTimeout(() => setCopiedCode(false), 2000);
  };

  const handleReaction = (emoji: string) => {
    listenTogetherRelay.sendReaction(emoji);
  };

  const handleLeave = () => {
    listenTogetherRelay.leaveRoom();
    closeModal();
  };

  const handleSeekClick = (e: React.MouseEvent<HTMLDivElement>) => {
    if (!canControlRoom || (!currentTrack && !remoteJamTrack) || durationSec <= 0) return;
    const rect = e.currentTarget.getBoundingClientRect();
    const ratio = Math.min(1, Math.max(0, (e.clientX - rect.left) / rect.width));
    const targetSec = ratio * durationSec;
    setLiveAudioTime(targetSec);
    seek(targetSec);
  };

  return createPortal(
    <div className="fixed inset-0 z-[9999] flex items-center justify-center p-3 sm:p-4 bg-black/80 backdrop-blur-md">
      <motion.div
        initial={{ opacity: 0, scale: 0.96, y: 12 }}
        animate={{ opacity: 1, scale: 1, y: 0 }}
        exit={{ opacity: 0, scale: 0.96, y: 12 }}
        transition={{ duration: 0.18 }}
        className={`relative w-full max-w-md max-h-[85vh] flex flex-col bg-zinc-950/95 border border-white/10 rounded-2xl shadow-2xl overflow-hidden backdrop-blur-2xl ${
          isMatte ? 'theme-matte' : ''
        }`}
        style={{
          boxShadow: isMatte
            ? '0 24px 48px -12px rgba(0, 0, 0, 0.7)'
            : `0 24px 56px -12px rgba(0, 0, 0, 0.8), 0 0 36px ${colorToRgba(themeAccent, 0.14)}`,
        }}
      >
        <div
          className="absolute top-0 inset-x-0 h-[2px] pointer-events-none"
          style={{
            background: isMatte
              ? 'rgba(255, 255, 255, 0.2)'
              : `linear-gradient(90deg, transparent, ${themeAccent}, transparent)`,
          }}
        />

        {/* Pinned Compact Header */}
        <div className="shrink-0 px-4 py-3.5 border-b border-white/10 flex items-center justify-between gap-3">
          <div className="min-w-0">
            <div className="flex items-center gap-2">
              <span
                className="inline-flex items-center gap-1.5 px-2 py-0.5 rounded-full text-[10px] font-semibold tracking-wide uppercase"
                style={{
                  backgroundColor: colorToRgba(themeAccent, 0.12),
                  borderColor: colorToRgba(themeAccent, 0.25),
                  borderWidth: '1px',
                  color: themeAccent,
                }}
              >
                <Radio className="w-3 h-3 animate-pulse" style={{ color: themeAccent }} />
                Wavelength
              </span>
              {isInRoom && isHost && (
                <span
                  className="inline-flex items-center gap-1 text-[10px] font-bold px-2 py-0.5 rounded-full border"
                  style={{
                    color: themeAccent,
                    backgroundColor: colorToRgba(themeAccent, 0.12),
                    borderColor: colorToRgba(themeAccent, 0.25),
                  }}
                >
                  <Crown className="w-2.5 h-2.5" /> Host
                </span>
              )}
            </div>
            <h2 className="text-lg font-bold font-heading text-white tracking-tight mt-1 truncate">
              {isInRoom ? `Wavelength · ${roomCode}` : 'Wavelength'}
            </h2>
          </div>

          <button
            onClick={closeModal}
            className="p-2 rounded-xl text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer shrink-0"
            aria-label="Close Wavelength Modal"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        {/* Scrollable Middle Body */}
        <div className="flex-1 overflow-y-auto min-h-0 p-4 space-y-3.5">
          {!isInRoom ? (
            <>
              {/* Tab Selector */}
              <div className="grid grid-cols-2 p-1 rounded-xl bg-zinc-900 border border-white/5">
                <button
                  onClick={() => setActiveTab('create')}
                  className={`py-2 px-3 rounded-lg text-xs font-semibold tracking-wide transition-all cursor-pointer ${
                    activeTab === 'create'
                      ? 'font-bold shadow-md'
                      : 'text-zinc-400 hover:text-white'
                  }`}
                  style={
                    activeTab === 'create'
                      ? {
                          backgroundColor: isMatte ? '#f4f4f5' : themeAccent,
                          color: '#09090b',
                        }
                      : {}
                  }
                >
                  Host Session
                </button>
                <button
                  onClick={() => setActiveTab('join')}
                  className={`py-2 px-3 rounded-lg text-xs font-semibold tracking-wide transition-all cursor-pointer ${
                    activeTab === 'join'
                      ? 'font-bold shadow-md'
                      : 'text-zinc-400 hover:text-white'
                  }`}
                  style={
                    activeTab === 'join'
                      ? {
                          backgroundColor: isMatte ? '#f4f4f5' : themeAccent,
                          color: '#09090b',
                        }
                      : {}
                  }
                >
                  Join Room
                </button>
              </div>

              {/* Nickname Input */}
              <div className="space-y-1.5">
                <label className="text-xs font-semibold text-zinc-300">Your Nickname</label>
                <input
                  type="text"
                  value={userName}
                  onChange={(e) => setUserName(e.target.value)}
                  onBlur={() => {
                    if (!userName.trim()) {
                      setUserName('Listener');
                    }
                  }}
                  placeholder="Enter your name"
                  maxLength={25}
                  className="w-full px-3.5 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white text-sm focus:outline-none focus:border-white/25 transition-colors"
                />
              </div>

              {activeTab === 'create' ? (
                <div className="space-y-3.5">
                  <div className="flex items-center justify-between p-3 rounded-xl bg-zinc-900/60 border border-white/5">
                    <div className="space-y-0.5 pr-3">
                      <div className="text-xs font-semibold text-white flex items-center gap-1.5">
                        <Shield className="w-3.5 h-3.5" style={{ color: themeAccent }} />
                        Equal Host &amp; Listener Control
                      </div>
                      <p className="text-[11px] text-zinc-400">
                        Everyone can play, pause, seek &amp; switch tracks
                      </p>
                    </div>
                    <label className="relative inline-flex items-center cursor-pointer shrink-0">
                      <input
                        type="checkbox"
                        checked={allowGuestControl}
                        onChange={(e) => setAllowGuestControl(e.target.checked)}
                        className="sr-only peer"
                      />
                      <div
                        className="w-9 h-5 bg-zinc-800 rounded-full peer peer-checked:after:translate-x-full peer-checked:after:border-white after:content-[''] after:absolute after:top-[2px] after:left-[2px] after:bg-white after:border-zinc-300 after:border after:rounded-full after:h-4 after:w-4 after:transition-all"
                        style={
                          allowGuestControl
                            ? { backgroundColor: isMatte ? '#f4f4f5' : themeAccent }
                            : {}
                        }
                      />
                    </label>
                  </div>

                  <button
                    onClick={handleCreate}
                    disabled={isProcessing}
                    className="w-full py-2.5 px-4 rounded-xl font-bold text-sm flex items-center justify-center gap-2 transition-all disabled:opacity-50 active:scale-[0.98] cursor-pointer"
                    style={{
                      backgroundColor: isMatte ? '#f4f4f5' : themeAccent,
                      color: '#09090b',
                      boxShadow: isMatte ? 'none' : `0 8px 24px ${colorToRgba(themeAccent, 0.25)}`,
                    }}
                  >
                    <Radio className="w-4 h-4" />
                    {isProcessing ? 'Starting...' : 'Start Wavelength'}
                  </button>
                </div>
              ) : (
                <div className="space-y-3.5">
                  <div className="space-y-1.5">
                    <label className="text-xs font-semibold text-zinc-300">
                      6-Character Room Code
                    </label>
                    <input
                      ref={joinCodeInputRef}
                      type="text"
                      value={inputCode}
                      maxLength={6}
                      onChange={(e) =>
                        setInputCode(
                          e.target.value.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 6)
                        )
                      }
                      onPaste={(e) => {
                        const pasted = e.clipboardData?.getData('text') || '';
                        const clean = pasted.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 6);
                        if (!clean) return;
                        e.preventDefault();
                        setInputCode(clean);
                        if (clean.length === 6 && !isProcessing && (userName.trim() || 'Listener')) {
                          joinWithCode(clean);
                        }
                      }}
                      placeholder="e.g. K7M9P2"
                      className="w-full px-3.5 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white text-lg tracking-widest font-mono text-center uppercase focus:outline-none focus:border-white/25 transition-colors"
                    />
                  </div>

                  <button
                    onClick={handleJoin}
                    disabled={isProcessing || inputCode.length < 6}
                    className="w-full py-2.5 px-4 rounded-xl font-bold text-sm flex items-center justify-center gap-2 transition-all disabled:opacity-50 active:scale-[0.98] cursor-pointer"
                    style={{
                      backgroundColor: isMatte ? '#f4f4f5' : themeAccent,
                      color: '#09090b',
                      boxShadow: isMatte ? 'none' : `0 8px 24px ${colorToRgba(themeAccent, 0.25)}`,
                    }}
                  >
                    <Users className="w-4 h-4" />
                    {isProcessing ? 'Connecting...' : 'Join Wavelength'}
                  </button>
                </div>
              )}
            </>
          ) : (
            <>
              {/* Compact Room Code Bar */}
              <div
                className="p-3 rounded-xl border flex items-center justify-between gap-3"
                style={{
                  backgroundColor: isMatte
                    ? 'rgba(24, 24, 27, 0.65)'
                    : colorToRgba(themeAccent, 0.08),
                  borderColor: isMatte
                    ? 'rgba(255, 255, 255, 0.1)'
                    : colorToRgba(themeAccent, 0.25),
                }}
              >
                <div className="min-w-0">
                  <div className="flex items-center gap-1.5 mb-0.5">
                    <span
                      className={`w-2 h-2 rounded-full ${
                        isConnecting && !isHost && members.length <= 1
                          ? 'bg-amber-400 animate-pulse'
                          : 'bg-emerald-400'
                      }`}
                    />
                    <span
                      className={`text-[11px] font-semibold ${
                        isConnecting && !isHost && members.length <= 1
                          ? 'text-amber-300'
                          : 'text-emerald-400'
                      }`}
                    >
                      {isConnecting && !isHost && members.length <= 1
                        ? 'Connecting...'
                        : 'Live Sync Active'}
                    </span>
                  </div>
                  <div
                    className="text-xl font-mono font-black tracking-widest leading-none"
                    style={{ color: isMatte ? '#ffffff' : themeAccent }}
                  >
                    {roomCode}
                  </div>
                </div>

                <div className="flex items-center gap-1.5 shrink-0">
                  <button
                    type="button"
                    onClick={() => setShowQrCode((v) => !v)}
                    className="flex items-center gap-1 px-2.5 py-1.5 rounded-lg bg-white/5 hover:bg-white/15 border border-white/10 text-zinc-200 text-xs font-semibold cursor-pointer"
                    title="Show Wavelength room QR code"
                  >
                    <QrCode className="w-3.5 h-3.5" />
                    <span>{showQrCode ? 'Hide QR' : 'QR'}</span>
                  </button>
                  <button
                    onClick={handleCopyCode}
                    className="flex items-center gap-1.5 px-3 py-1.5 rounded-lg transition-colors border text-xs font-semibold cursor-pointer shrink-0"
                    style={{
                      backgroundColor: colorToRgba(themeAccent, 0.14),
                      borderColor: colorToRgba(themeAccent, 0.28),
                      color: themeAccent,
                    }}
                  >
                    {copiedCode ? (
                      <>
                        <Check className="w-3.5 h-3.5 text-emerald-400" />
                        <span className="text-emerald-400">Copied</span>
                      </>
                    ) : (
                      <>
                        <Copy className="w-3.5 h-3.5" />
                        <span>Copy Code</span>
                      </>
                    )}
                  </button>
                </div>
              </div>

              {showQrCode && roomCode && (
                <div className="p-3 rounded-xl bg-zinc-900/90 border border-white/10 flex items-center justify-between gap-3">
                  <QrCodeCard value={`melo://wavelength/${roomCode}`} size={104} />
                  <div className="flex-1 min-w-0 space-y-1">
                    <p className="text-xs font-bold text-white">Scan to join Wavelength</p>
                    <p className="text-[11px] text-zinc-400">
                      Friends on mobile can enter room{' '}
                      <span className="text-white font-mono font-bold">{roomCode}</span> or scan this QR.
                    </p>
                  </div>
                </div>
              )}

              {/* Compact Now Playing Card with Inline Transport & Seek */}
              <div className="p-3 rounded-xl bg-zinc-900/90 border border-white/10 space-y-2.5">
                {currentTrack ? (
                  <>
                    <div className="flex items-center gap-3 min-w-0">
                      {currentTrack.albumArt ? (
                        <img
                          src={currentTrack.albumArt}
                          alt={currentTrack.title}
                          className="w-11 h-11 rounded-lg object-cover border border-white/10 shrink-0"
                        />
                      ) : (
                        <div className="w-11 h-11 rounded-lg bg-zinc-800 flex items-center justify-center shrink-0">
                          <Music className="w-5 h-5 text-zinc-500" />
                        </div>
                      )}
                      <div className="flex-1 min-w-0">
                        <div
                          className="text-[10px] font-semibold uppercase tracking-wider flex items-center gap-1.5"
                          style={{ color: themeAccent }}
                        >
                          {isPlaying ? (
                            <>
                              <EqualizerBars
                                isPlaying={true}
                                barColor={isMatte ? 'bg-white' : undefined}
                              />
                              <span>Playing in Sync</span>
                            </>
                          ) : (
                            <span>Paused</span>
                          )}
                        </div>
                        <div className="text-sm font-bold text-white truncate">
                          {currentTrack.title}
                        </div>
                        <div className="text-[11px] text-zinc-400 truncate">
                          {currentTrack.artist}
                        </div>
                      </div>

                      {/* Inline Compact Transport Buttons */}
                      <div className="flex items-center gap-1 shrink-0">
                        <button
                          type="button"
                          onClick={playPrevious}
                          disabled={!canControlRoom}
                          className="p-1.5 rounded-lg text-zinc-300 hover:text-white hover:bg-white/10 disabled:opacity-35 transition-colors cursor-pointer"
                          title={canControlRoom ? 'Previous track' : 'Host-only mode active'}
                        >
                          <SkipBack className="w-3.5 h-3.5 fill-current" />
                        </button>
                        <button
                          type="button"
                          onClick={togglePlay}
                          disabled={!canControlRoom}
                          className="w-8 h-8 rounded-full flex items-center justify-center bg-white text-zinc-950 hover:bg-zinc-200 disabled:opacity-40 transition-all cursor-pointer"
                          title={canControlRoom ? (isPlaying ? 'Pause' : 'Play') : 'Host-only mode active'}
                        >
                          {isPlaying ? (
                            <Pause className="w-3.5 h-3.5 fill-current" />
                          ) : (
                            <Play className="w-3.5 h-3.5 fill-current ml-0.5" />
                          )}
                        </button>
                        <button
                          type="button"
                          onClick={() => nextTrack()}
                          disabled={!canControlRoom}
                          className="p-1.5 rounded-lg text-zinc-300 hover:text-white hover:bg-white/10 disabled:opacity-35 transition-colors cursor-pointer"
                          title={canControlRoom ? 'Next track' : 'Host-only mode active'}
                        >
                          <SkipForward className="w-3.5 h-3.5 fill-current" />
                        </button>
                      </div>
                    </div>

                    {/* Interactive Progress Bar */}
                    <div className="space-y-1">
                      <div
                        onClick={handleSeekClick}
                        className={`h-1.5 rounded-full bg-white/10 overflow-hidden ${
                          canControlRoom && durationSec > 0 ? 'cursor-pointer hover:h-2 transition-all' : ''
                        }`}
                        title={canControlRoom ? 'Click to seek' : 'Playback controlled by host'}
                      >
                        <div
                          className="h-full rounded-full transition-all duration-150"
                          style={{
                            width: `${progressPct}%`,
                            backgroundColor: isMatte ? '#f4f4f5' : themeAccent,
                          }}
                        />
                      </div>
                      <div className="flex items-center justify-between text-[10px] font-mono text-zinc-500">
                        <span>{formatClock(displayCurrentTime)}</span>
                        <span>{formatClock(durationSec)}</span>
                      </div>
                    </div>
                  </>
                ) : (
                  <p className="text-xs text-zinc-400 text-center py-2">
                    Pick any song to start Wavelength together.
                  </p>
                )}
              </div>

              {/* Compact Collaborative Wavelength Queue */}
              <div className="space-y-1.5">
                <div className="flex items-center justify-between text-xs font-semibold text-zinc-300">
                  <span className="flex items-center gap-1.5">
                    <ListMusic className="w-3.5 h-3.5" style={{ color: themeAccent }} />
                    Wavelength Queue ({jamQueue.length})
                  </span>
                  <span className="text-[10px] font-medium text-zinc-400">
                    {jamQueue.length > 0
                      ? canControlRoom
                        ? 'Click track to play now'
                        : 'Auto-advances in sync'
                      : 'Personal queue paused'}
                  </span>
                </div>

                {jamQueue.length === 0 ? (
                  <div className="p-2.5 rounded-xl bg-zinc-900/50 border border-white/5 text-[11px] text-zinc-400 text-center">
                    No songs queued yet. Add any song from MELØ or let Wavelength Autoplay pick next.
                  </div>
                ) : (
                  <div className="max-h-28 overflow-y-auto space-y-1 pr-1">
                    {jamQueue.map((item, idx) => (
                      <div
                        key={item.queueItemId}
                        onClick={() => {
                          if (canControlRoom) {
                            listenTogetherRelay.playFromJamQueue(idx);
                          }
                        }}
                        className={`group flex items-center justify-between gap-2 p-2 rounded-lg bg-zinc-900/60 border border-white/5 text-xs transition-colors ${
                          canControlRoom
                            ? 'hover:bg-white/[0.08] hover:border-white/15 cursor-pointer'
                            : ''
                        }`}
                        title={canControlRoom ? `Play "${item.track.title}" now` : undefined}
                      >
                        <div className="flex items-center gap-2 min-w-0 flex-1">
                          {canControlRoom && (
                            <Play className="w-3 h-3 text-zinc-400 group-hover:text-white shrink-0 fill-current transition-colors" />
                          )}
                          <div className="min-w-0 flex-1">
                            <p className="font-semibold text-white truncate">{item.track.title}</p>
                            <p className="text-[10px] text-zinc-400 truncate">
                              {item.track.artist} · Added by {item.addedByName}
                            </p>
                          </div>
                        </div>
                        {canControlRoom && (
                          <div
                            className="flex items-center gap-0.5 shrink-0"
                            onClick={(e) => e.stopPropagation()}
                          >
                            <button
                              type="button"
                              disabled={idx === 0}
                              onClick={() => listenTogetherRelay.reorderJamQueue(idx, idx - 1)}
                              className="p-1 rounded text-zinc-400 hover:text-white hover:bg-white/10 disabled:opacity-30 cursor-pointer"
                              title="Move Up"
                            >
                              <ChevronUp className="w-3.5 h-3.5" />
                            </button>
                            <button
                              type="button"
                              disabled={idx === jamQueue.length - 1}
                              onClick={() => listenTogetherRelay.reorderJamQueue(idx, idx + 1)}
                              className="p-1 rounded text-zinc-400 hover:text-white hover:bg-white/10 disabled:opacity-30 cursor-pointer"
                              title="Move Down"
                            >
                              <ChevronDown className="w-3.5 h-3.5" />
                            </button>
                            <button
                              type="button"
                              onClick={() => listenTogetherRelay.removeFromJamQueue(item.queueItemId)}
                              className="p-1 rounded text-zinc-400 hover:text-rose-400 hover:bg-rose-500/10 cursor-pointer"
                              title="Remove from Wavelength Queue"
                            >
                              <Trash2 className="w-3.5 h-3.5" />
                            </button>
                          </div>
                        )}
                      </div>
                    ))}
                  </div>
                )}
              </div>

              {/* Wavelength Smart Autoplay Toggle */}
              <div className="flex items-center justify-between p-2.5 rounded-xl bg-zinc-900/70 border border-white/5">
                <div className="space-y-0.5 pr-3">
                  <div className="text-xs font-semibold text-white flex items-center gap-1.5">
                    <Radio className="w-3.5 h-3.5" style={{ color: themeAccent }} />
                    Wavelength Autoplay
                  </div>
                  <p className="text-[11px] text-zinc-400">
                    {jamAutoplay
                      ? 'Automatically queue & play similar tracks when Wavelength Queue empties'
                      : 'Pause cleanly at the end of the Wavelength Queue'}
                  </p>
                </div>
                {isHost ? (
                  <label className="relative inline-flex items-center cursor-pointer shrink-0">
                    <input
                      type="checkbox"
                      checked={jamAutoplay}
                      onChange={(e) => setJamAutoplay(e.target.checked)}
                      className="sr-only peer"
                    />
                    <div
                      className="w-9 h-5 bg-zinc-800 rounded-full peer peer-checked:after:translate-x-full peer-checked:after:border-white after:content-[''] after:absolute after:top-[2px] after:left-[2px] after:bg-white after:border-zinc-300 after:border after:rounded-full after:h-4 after:w-4 after:transition-all"
                      style={
                        jamAutoplay
                          ? { backgroundColor: isMatte ? '#f4f4f5' : themeAccent }
                          : {}
                      }
                    />
                  </label>
                ) : (
                  <span
                    className={`text-[10px] font-bold px-2 py-1 rounded-md border shrink-0 ${
                      jamAutoplay
                        ? 'bg-emerald-500/15 text-emerald-400 border-emerald-500/30'
                        : 'bg-zinc-800 text-zinc-400 border-white/10'
                    }`}
                  >
                    {jamAutoplay ? 'Autoplay ON' : 'Autoplay OFF'}
                  </span>
                )}
              </div>

              {/* Equal Host & Listener Control */}
              <div className="flex items-center justify-between p-2.5 rounded-xl bg-zinc-900/70 border border-white/5">
                <div className="space-y-0.5 pr-3">
                  <div className="text-xs font-semibold text-white flex items-center gap-1.5">
                    <Shield className="w-3.5 h-3.5" style={{ color: themeAccent }} />
                    Equal Host &amp; Listener Control
                  </div>
                  <p className="text-[11px] text-zinc-400">
                    {allowGuestControl
                      ? 'Everyone can play, pause, seek & switch tracks'
                      : 'Host-only mode active'}
                  </p>
                </div>
                {isHost ? (
                  <label className="relative inline-flex items-center cursor-pointer shrink-0">
                    <input
                      type="checkbox"
                      checked={allowGuestControl}
                      onChange={(e) => listenTogetherRelay.setAllowGuestControl(e.target.checked)}
                      className="sr-only peer"
                    />
                    <div
                      className="w-9 h-5 bg-zinc-800 rounded-full peer peer-checked:after:translate-x-full peer-checked:after:border-white after:content-[''] after:absolute after:top-[2px] after:left-[2px] after:bg-white after:border-zinc-300 after:border after:rounded-full after:h-4 after:w-4 after:transition-all"
                      style={
                        allowGuestControl
                          ? { backgroundColor: isMatte ? '#f4f4f5' : themeAccent }
                          : {}
                      }
                    />
                  </label>
                ) : (
                  <span
                    className={`text-[10px] font-bold px-2 py-1 rounded-md border shrink-0 ${
                      allowGuestControl
                        ? 'bg-emerald-500/15 text-emerald-400 border-emerald-500/30'
                        : 'bg-zinc-800 text-zinc-400 border-white/10'
                    }`}
                  >
                    {allowGuestControl ? 'Equal Control ON' : 'Host Only'}
                  </span>
                )}
              </div>

              {/* Connected Listeners */}
              <div className="space-y-1.5">
                <div className="text-xs font-semibold text-zinc-400 flex items-center justify-between">
                  <span>Connected Listeners ({members.length || 1})</span>
                </div>
                <div className="max-h-24 overflow-y-auto space-y-1 pr-1">
                  {members.map((m) => (
                    <div
                      key={m.id}
                      className="flex items-center justify-between px-2.5 py-1.5 rounded-lg bg-zinc-900/50 border border-white/5 text-xs"
                    >
                      <div className="flex items-center gap-2 min-w-0">
                        <div
                          className="w-5 h-5 rounded-full bg-zinc-800 flex items-center justify-center font-bold text-[10px] shrink-0"
                          style={{ color: themeAccent }}
                        >
                          {m.name.charAt(0).toUpperCase()}
                        </div>
                        <span className="text-zinc-200 font-medium truncate">
                          {m.name} {m.name === userName && '(You)'}
                        </span>
                      </div>
                      {m.isHost && (
                        <span
                          className="text-[10px] font-bold flex items-center gap-1 px-1.5 py-0.5 rounded border shrink-0"
                          style={{
                            color: themeAccent,
                            backgroundColor: colorToRgba(themeAccent, 0.12),
                            borderColor: colorToRgba(themeAccent, 0.25),
                          }}
                        >
                          <Crown className="w-2.5 h-2.5" /> DJ
                        </span>
                      )}
                    </div>
                  ))}
                </div>
              </div>

              {/* Compact Live Reactions */}
              <div className="space-y-1">
                <span className="text-[10px] text-zinc-400 font-semibold uppercase tracking-wider">
                  Live Reactions
                </span>
                <div className="flex items-center justify-between gap-1 p-1.5 rounded-xl bg-zinc-900 border border-white/5">
                  {['🔥', '❤️', '🎵', '⚡', '🤯', '👏'].map((emoji) => (
                    <button
                      key={emoji}
                      onClick={() => handleReaction(emoji)}
                      className="text-lg px-2 py-1 rounded-lg hover:bg-white/10 active:scale-125 transition-transform cursor-pointer"
                      title={`React with ${emoji}`}
                    >
                      {emoji}
                    </button>
                  ))}
                </div>
              </div>
            </>
          )}
        </div>

        {/* Pinned Footer for Active Room */}
        {isInRoom && (
          <div className="shrink-0 p-3.5 border-t border-white/10 bg-zinc-950/90">
            <button
              onClick={handleLeave}
              className="w-full py-2.5 px-4 rounded-xl bg-red-500/10 hover:bg-red-500/20 border border-red-500/20 text-red-400 font-semibold text-xs flex items-center justify-center gap-2 transition-colors cursor-pointer"
            >
              <LogOut className="w-3.5 h-3.5" />
              Leave Wavelength
            </button>
          </div>
        )}
      </motion.div>
    </div>,
    document.body
  );
}
