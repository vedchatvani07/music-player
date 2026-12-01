/* Hallmark · genre: atmospheric · macrostructure: Modal · design-system: design.md · designed-as-app */
'use client';

import React, { useState } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import {
  Users,
  Radio,
  Copy,
  Check,
  Crown,
  Share2,
  Sparkles,
  Volume2,
  Music,
  X,
  Play,
  Pause,
  LogOut,
  Shield,
  Zap,
  Layers,
} from 'lucide-react';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';
import { usePlayerStore } from '../../store/usePlayerStore';
import { useUIStore, ThemePalette, BackgroundStyle } from '../../store/useUIStore';
import { THEME_PALETTES, colorToRgba } from '../../lib/themePalettes';
import { useCoverColors } from '../../hooks/useCoverColors';
import { listenTogetherRelay } from '../../lib/listenTogetherRelay';
import { EqualizerBars } from '../ui/EqualizerBars';
import { toast } from 'sonner';

export function ListenTogetherModal() {
  const {
    isOpen,
    closeModal,
    isInRoom,
    roomCode,
    isHost,
    hostName,
    userName,
    setUserName,
    members,
    allowGuestControl,
    setAllowGuestControl,
    syncLatencyMs,
    isConnected,
  } = useListenTogetherStore();

  const { currentTrack, isPlaying } = usePlayerStore();
  const { themePalette, backgroundStyle } = useUIStore();

  const coverColors = useCoverColors(currentTrack?.albumArt || '');
  const currentPalette = THEME_PALETTES[themePalette] || THEME_PALETTES.chameleon;

  // Resolve dynamic theme colors
  let themeAccent = currentPalette.accent;
  let themeGlow = currentPalette.glow;

  if (themePalette === 'chameleon') {
    if (coverColors && coverColors[0]) {
      themeAccent = coverColors[0];
      themeGlow = colorToRgba(coverColors[0], 0.5);
    } else {
      themeAccent = '#38bdf8';
      themeGlow = 'rgba(56, 189, 248, 0.5)';
    }
  }

  const isMatte = backgroundStyle === 'matte' || themePalette === 'minimal';

  const [activeTab, setActiveTab] = useState<'create' | 'join'>('create');
  const [inputCode, setInputCode] = useState('');
  const [copiedCode, setCopiedCode] = useState(false);
  const [isProcessing, setIsProcessing] = useState(false);

  if (!isOpen) return null;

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

  const handleJoin = async () => {
    if (!inputCode.trim()) {
      toast.error('Please enter a 6-digit room code');
      return;
    }
    setIsProcessing(true);
    const effectiveUserName = userName.trim() || 'Listener';
    try {
      const ok = await listenTogetherRelay.joinRoom(inputCode, effectiveUserName);
      if (ok) {
        setInputCode('');
      }
    } finally {
      setIsProcessing(false);
    }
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

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/80 backdrop-blur-md">
      <motion.div
        initial={{ opacity: 0, scale: 0.95, y: 15 }}
        animate={{ opacity: 1, scale: 1, y: 0 }}
        exit={{ opacity: 0, scale: 0.95, y: 15 }}
        transition={{ duration: 0.2 }}
        className={`relative w-full max-w-lg bg-zinc-950/95 border border-white/10 rounded-2xl shadow-2xl overflow-hidden backdrop-blur-2xl ${
          isMatte ? 'theme-matte' : ''
        }`}
        style={{
          boxShadow: isMatte
            ? '0 25px 50px -12px rgba(0, 0, 0, 0.7)'
            : `0 25px 60px -12px rgba(0, 0, 0, 0.8), 0 0 40px ${colorToRgba(themeAccent, 0.15)}`,
        }}
      >
        {/* Dynamic Top Specular Gleam adhering strictly to active theme */}
        <div
          className="absolute top-0 inset-x-0 h-[2px] transition-colors duration-300"
          style={{
            background: isMatte
              ? 'rgba(255, 255, 255, 0.2)'
              : `linear-gradient(90deg, transparent, ${themeAccent}, transparent)`,
          }}
        />

        {/* Modal Header */}
        <div className="p-6 border-b border-white/5 flex items-start justify-between">
          <div className="space-y-1.5">
            <div
              className="inline-flex items-center gap-2 px-2.5 py-0.5 rounded-full text-xs font-semibold tracking-wide uppercase transition-colors"
              style={{
                backgroundColor: colorToRgba(themeAccent, 0.12),
                borderColor: colorToRgba(themeAccent, 0.25),
                borderWidth: '1px',
                color: themeAccent,
              }}
            >
              <Radio
                className="w-3.5 h-3.5 animate-pulse"
                style={{ color: themeAccent }}
              />
              Listen Together · Synced Playback
            </div>
            <h2 className="text-xl font-bold font-heading text-white tracking-tight pt-1">
              {isInRoom ? `Jam Room · ${roomCode}` : 'MELØ Live Jam'}
            </h2>
            <p className="text-xs text-zinc-400">
              {isInRoom
                ? 'Audio playback, tracks, and seek positions are synchronized in real-time'
                : 'Stream synchronously with friends anywhere in the world with zero audio drift'}
            </p>
          </div>
          <div className="flex items-center gap-1">
            <button
              onClick={closeModal}
              className="p-2 rounded-xl text-zinc-400 hover:text-white hover:bg-white/5 transition-colors cursor-pointer"
            >
              <X className="w-5 h-5"/>
            </button>
          </div>
        </div>

        {/* Modal Body */}
        <div className="p-6 space-y-6">
          {!isInRoom ? (
            /* ── LOBBY / SETUP VIEW ────────────────────────────────────────── */
            <>
              {/* Tab Selector */}
              <div className="grid grid-cols-2 p-1 rounded-xl bg-zinc-900 border border-white/5">
                <button
                  onClick={() => setActiveTab('create')}
                  className={`py-2 px-4 rounded-lg text-xs font-semibold tracking-wide transition-all ${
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
                  className={`py-2 px-4 rounded-lg text-xs font-semibold tracking-wide transition-all ${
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

              {/* User Name Input */}
              <div className="space-y-1.5">
                <label className="text-xs font-semibold text-zinc-300">
                  Your Nickname
                </label>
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
                  className="w-full px-3.5 py-2.5 rounded-xl bg-zinc-900 border border-white/10 text-white text-sm focus:outline-none transition-colors"
                  style={{
                    borderColor: 'rgba(255, 255, 255, 0.1)',
                  }}
                />
              </div>

              {activeTab === 'create' ? (
                /* Host Controls */
                <div className="space-y-4">
                  <div className="flex items-center justify-between p-3.5 rounded-xl bg-zinc-900/60 border border-white/5">
                    <div className="space-y-0.5">
                      <div className="text-xs font-semibold text-white flex items-center gap-1.5">
                        <Shield className="w-3.5 h-3.5" style={{ color: themeAccent }} />
                        Collaborative Jam Mode
                      </div>
                      <p className="text-[11px] text-zinc-400">
                        Allow guests to change tracks, pause, and seek
                      </p>
                    </div>
                    <label className="relative inline-flex items-center cursor-pointer">
                      <input
                        type="checkbox"
                        checked={allowGuestControl}
                        onChange={(e) => setAllowGuestControl(e.target.checked)}
                        className="sr-only peer"
                      />
                      <div
                        className="w-9 h-5 bg-zinc-800 peer-focus:outline-none rounded-full peer peer-checked:after:translate-x-full peer-checked:after:border-white after:content-[''] after:absolute after:top-[2px] after:left-[2px] after:bg-white after:border-zinc-300 after:border after:rounded-full after:h-4 after:w-4 after:transition-all"
                        style={
                          allowGuestControl
                            ? { backgroundColor: isMatte ? '#f4f4f5' : themeAccent }
                            : {}
                        }
                      ></div>
                    </label>
                  </div>

                  <button
                    onClick={handleCreate}
                    disabled={isProcessing}
                    className="w-full py-3 px-4 rounded-xl font-bold text-sm flex items-center justify-center gap-2 transition-all disabled:opacity-50 active:scale-[0.98]"
                    style={{
                      backgroundColor: isMatte ? '#f4f4f5' : themeAccent,
                      color: '#09090b',
                      boxShadow: isMatte ? 'none' : `0 8px 24px ${colorToRgba(themeAccent, 0.25)}`,
                    }}
                  >
                    <Radio className="w-4 h-4" />
                    {isProcessing ? 'Generating Room...' : 'Start Jamming Room'}
                  </button>
                </div>
              ) : (
                /* Join Controls */
                <div className="space-y-4">
                  <div className="space-y-1.5">
                    <label className="text-xs font-semibold text-zinc-300">
                      6-Digit Room Code
                    </label>
                    <input
                      type="text"
                      value={inputCode}
                      onChange={(e) =>
                        setInputCode(e.target.value.replace(/[^0-9]/g, '').slice(0, 6))
                      }
                      placeholder="e.g. 582914"
                      className="w-full px-3.5 py-3 rounded-xl bg-zinc-900 border border-white/10 text-white text-lg tracking-widest font-mono text-center focus:outline-none transition-colors"
                    />
                  </div>

                  <button
                    onClick={handleJoin}
                    disabled={isProcessing || inputCode.length < 6}
                    className="w-full py-3 px-4 rounded-xl font-bold text-sm flex items-center justify-center gap-2 transition-all disabled:opacity-50 active:scale-[0.98]"
                    style={{
                      backgroundColor: isMatte ? '#f4f4f5' : themeAccent,
                      color: '#09090b',
                      boxShadow: isMatte ? 'none' : `0 8px 24px ${colorToRgba(themeAccent, 0.25)}`,
                    }}
                  >
                    <Users className="w-4 h-4" />
                    {isProcessing ? 'Connecting...' : 'Join Jam Session'}
                  </button>
                </div>
              )}
            </>
          ) : (
            /* ── ACTIVE SESSION HUD ────────────────────────────────────────── */
            <>
              {/* Room Code Card */}
              <div
                className="p-4 rounded-xl border space-y-3 transition-colors"
                style={{
                  backgroundColor: isMatte ? 'rgba(24, 24, 27, 0.6)' : colorToRgba(themeAccent, 0.08),
                  borderColor: isMatte ? 'rgba(255, 255, 255, 0.1)' : colorToRgba(themeAccent, 0.25),
                }}
              >
                <div className="flex items-center justify-between">
                  <div className="flex items-center gap-2">
                    <span className="w-2 h-2 rounded-full bg-emerald-400 animate-ping" />
                    <span className="text-xs font-semibold text-emerald-400">
                      Live Sync Active
                    </span>
                    {syncLatencyMs > 0 && (
                      <span className="text-[10px] text-zinc-400">
                        (±{syncLatencyMs}ms)
                      </span>
                    )}
                  </div>
                  {isHost && (
                    <span
                      className="inline-flex items-center gap-1 text-[11px] font-bold px-2 py-0.5 rounded-md border"
                      style={{
                        color: themeAccent,
                        backgroundColor: colorToRgba(themeAccent, 0.12),
                        borderColor: colorToRgba(themeAccent, 0.25),
                      }}
                    >
                      <Crown className="w-3 h-3" /> Host DJ
                    </span>
                  )}
                </div>

                <div className="flex items-center justify-between bg-zinc-900/90 p-3 rounded-lg border border-white/5">
                  <div className="space-y-0.5">
                    <span className="text-[10px] text-zinc-400 uppercase tracking-widest font-semibold">
                      Room Code
                    </span>
                    <div
                      className="text-2xl font-mono font-black tracking-wider transition-colors"
                      style={{ color: isMatte ? '#ffffff' : themeAccent }}
                    >
                      {roomCode}
                    </div>
                  </div>
                  <div className="flex items-center gap-2">
                    <button
                      onClick={handleCopyCode}
                      className="flex items-center gap-1.5 px-3 py-2 rounded-lg transition-colors border text-xs font-semibold cursor-pointer"
                      style={{
                        backgroundColor: colorToRgba(themeAccent, 0.15),
                        borderColor: colorToRgba(themeAccent, 0.25),
                        color: themeAccent,
                      }}
                      title="Copy Room Code"
                    >
                      {copiedCode ? (
                        <>
                          <Check className="w-3.5 h-3.5 text-emerald-400" />
                          <span className="text-emerald-400">Copied!</span>
                        </>
                      ) : (
                        <>
                          <Copy className="w-3.5 h-3.5" />
                          <span>Copy Room Code</span>
                        </>
                      )}
                    </button>
                  </div>
                </div>
              </div>

              {/* Shared Track Card */}
              {currentTrack && (
                <div className="flex items-center gap-3 p-3 rounded-xl bg-zinc-900 border border-white/5">
                  {currentTrack.albumArt ? (
                    <img
                      src={currentTrack.albumArt}
                      alt={currentTrack.title}
                      className="w-12 h-12 rounded-lg object-cover border border-white/10"
                    />
                  ) : (
                    <div className="w-12 h-12 rounded-lg bg-zinc-800 flex items-center justify-center">
                      <Music className="w-6 h-6 text-zinc-500" />
                    </div>
                  )}
                  <div className="flex-1 min-w-0">
                    <div
                      className="text-xs font-semibold uppercase tracking-wider flex items-center gap-1.5"
                      style={{ color: themeAccent }}
                    >
                      {isPlaying ? (
                        <>
                          <EqualizerBars isPlaying={true} barColor={isMatte ? 'bg-white' : undefined} />
                          <span>Now Playing in Sync</span>
                        </>
                      ) : (
                        <span>Paused</span>
                      )}
                    </div>
                    <div className="text-sm font-bold text-white truncate">
                      {currentTrack.title}
                    </div>
                    <div className="text-xs text-zinc-400 truncate">
                      {currentTrack.artist}
                    </div>
                  </div>
                </div>
              )}

              {/* Connected Listeners */}
              <div className="space-y-2">
                {/* Equal Host & Listener Control Toggle (Live in Room) */}
                <div className="flex items-center justify-between p-3 rounded-xl bg-zinc-900/70 border border-white/5">
                  <div className="space-y-0.5 pr-3">
                    <div className="text-xs font-semibold text-white flex items-center gap-1.5">
                      <Shield className="w-3.5 h-3.5" style={{ color: themeAccent }} />
                      Equal Host &amp; Listener Control
                    </div>
                    <p className="text-[11px] text-zinc-400">
                      {allowGuestControl
                        ? 'Everyone can play, pause, seek & switch tracks'
                        : 'Host-only mode: only the host controls playback'}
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
                        className="w-9 h-5 bg-zinc-800 peer-focus:outline-none rounded-full peer peer-checked:after:translate-x-full peer-checked:after:border-white after:content-[''] after:absolute after:top-[2px] after:left-[2px] after:bg-white after:border-zinc-300 after:border after:rounded-full after:h-4 after:w-4 after:transition-all"
                        style={
                          allowGuestControl
                            ? { backgroundColor: isMatte ? '#f4f4f5' : themeAccent }
                            : {}
                        }
                      ></div>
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

                <div className="text-xs font-semibold text-zinc-400 flex items-center justify-between pt-1">
                  <span>Connected Listeners ({members.length || 1})</span>
                  <span className="text-[10px] text-zinc-500 font-normal">
                    {allowGuestControl
                      ? 'Collaborative mode active'
                      : 'Host controls only'}
                  </span>
                </div>
                <div className="max-h-36 overflow-y-auto space-y-1.5 pr-1">
                  {members.map((m) => (
                    <div
                      key={m.id}
                      className="flex items-center justify-between p-2 rounded-lg bg-zinc-900/50 border border-white/5 text-xs"
                    >
                      <div className="flex items-center gap-2">
                        <div
                          className="w-6 h-6 rounded-full bg-zinc-800 flex items-center justify-center font-bold text-[10px]"
                          style={{ color: themeAccent }}
                        >
                          {m.name.charAt(0).toUpperCase()}
                        </div>
                        <span className="text-zinc-200 font-medium">
                          {m.name} {m.name === userName && '(You)'}
                        </span>
                      </div>
                      {m.isHost && (
                        <span
                          className="text-[10px] font-bold flex items-center gap-1 px-1.5 py-0.5 rounded border"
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

              {/* Instant Emoji Reaction Bar */}
              <div className="space-y-1.5 pt-2">
                <span className="text-[10px] text-zinc-400 font-semibold uppercase tracking-wider">
                  Live Reactions (Instant Screen Burst)
                </span>
                <div className="flex items-center justify-between gap-1 p-2 rounded-xl bg-zinc-900 border border-white/5">
                  {['🔥', '❤️', '🎵', '⚡', '🤯', '👏'].map((emoji) => (
                    <button
                      key={emoji}
                      onClick={() => handleReaction(emoji)}
                      className="text-xl p-2 rounded-lg hover:bg-white/10 active:scale-125 transition-transform"
                      title={`React with ${emoji}`}
                    >
                      {emoji}
                    </button>
                  ))}
                </div>
              </div>

              {/* Leave Room Button */}
              <div className="pt-2">
                <button
                  onClick={handleLeave}
                  className="w-full py-2.5 px-4 rounded-xl bg-red-500/10 hover:bg-red-500/20 border border-red-500/20 text-red-400 font-semibold text-xs flex items-center justify-center gap-2 transition-colors"
                >
                  <LogOut className="w-3.5 h-3.5" />
                  Leave Jam Room
                </button>
              </div>
            </>
          )}
        </div>
      </motion.div>
    </div>
  );
}
