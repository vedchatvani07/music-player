import React, { useState, useRef, useEffect } from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { Radio, Check, Sparkles, ChevronUp, Music2, RefreshCcw, Settings, Zap, Download, Loader2 } from 'lucide-react';
import { usePlayerStore, TrackAvailableSource, getTrackId } from '../../store/usePlayerStore';
import { useUIStore } from '../../store/useUIStore';
import { useOfflineModeStore } from '../../store/useOfflineModeStore';
import { switchCurrentTrackSource, probeAvailableSources } from '../../hooks/useAudioPlayer';
import {
  downloadTrackAsFlac,
  normalizeExternalAddonBaseUrl,
  isLosslessAllowedByOutputPolicy,
} from '../../lib/externalLosslessAddon';
import {
  useDownloadProgressStore,
  getActiveDownloadForTrack,
  formatDownloadMegabytes,
  matchLocalFlacEntry,
} from '../../store/useDownloadProgressStore';

export function AudioSourceSwitcher({ className = '' }: { className?: string }) {
  const [isOpen, setIsOpen] = useState(false);
  const [isProbing, setIsProbing] = useState(false);
  const [flacStatus, setFlacStatus] = useState<'idle' | 'downloading' | 'saved'>('idle');
  const containerRef = useRef<HTMLDivElement>(null);

  const {
    currentTrack,
    activeStreamSource,
    activeStreamIdentity,
    verifiedAudioTelemetry,
    availableSourcesForCurrentTrack,
    preferredAudioProfile,
  } = usePlayerStore();
  const openSettingsModal = useUIStore((s) => s.openSettingsModal);
  const externalLosslessUrl = useUIStore((s) => s.externalLosslessUrl);
  const losslessAddons = useUIStore((s) => s.losslessAddons);
  const externalLosslessQuality = useUIStore((s) => s.externalLosslessQuality);
  const losslessOutputPolicy = useUIStore((s) => s.losslessOutputPolicy);
  const effectiveOfflineMode = useOfflineModeStore((s) => s.effectiveOfflineMode);
  const hasConfiguredLossless = Boolean(
    losslessOutputPolicy !== 'off' &&
      ((Array.isArray(losslessAddons) &&
        losslessAddons.some((a) => a.enabled && normalizeExternalAddonBaseUrl(a.url))) ||
        normalizeExternalAddonBaseUrl(externalLosslessUrl))
  );
  const [outputSupportsLossless, setOutputSupportsLossless] = useState(true);
  const activeDownloads = useDownloadProgressStore((s) => s.activeDownloads);
  const downloadedFlacs = useDownloadProgressStore((s) => s.downloadedFlacs);
  const activeProgress = getActiveDownloadForTrack(activeDownloads, currentTrack);
  const localFlacMatch = matchLocalFlacEntry(currentTrack, downloadedFlacs);

  useEffect(() => {
    if (!isOpen || !hasConfiguredLossless) return;
    isLosslessAllowedByOutputPolicy()
      .then((ok) => setOutputSupportsLossless(ok))
      .catch(() => {});
  }, [isOpen, hasConfiguredLossless, losslessOutputPolicy]);

  // Close dropup when clicking outside
  useEffect(() => {
    const handleClickOutside = (e: MouseEvent) => {
      if (containerRef.current && !containerRef.current.contains(e.target as Node)) {
        setIsOpen(false);
      }
    };
    if (isOpen) {
      document.addEventListener('mousedown', handleClickOutside);
    }
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [isOpen]);

  useEffect(() => {
    setFlacStatus('idle');
  }, [currentTrack?.id, currentTrack?.title]);

  if (!currentTrack) return null;

  const isLiveRadio = Boolean((currentTrack as any).isLiveRadio || currentTrack.provider === 'radio');
  const isLocalFlac = Boolean((currentTrack as any).isLocalFlac || currentTrack.provider === 'local_flac');
  const currentDisplayLabel = isLiveRadio
    ? 'Live Radio'
    : isLocalFlac
    ? 'Local FLAC'
    : (activeStreamIdentity?.sourceLabel || activeStreamSource || 'YouTube Music');
  const verifiedBadgeText =
    verifiedAudioTelemetry?.displayBadge || null;

  const handleManualProbe = async (e: React.MouseEvent) => {
    e.stopPropagation();
    if (!currentTrack || isProbing || isLiveRadio) return;
    setIsProbing(true);
    try {
      await probeAvailableSources(currentTrack);
    } finally {
      setIsProbing(false);
    }
  };

  const handleSelectSource = async (sourceId: string) => {
    if (isLiveRadio) return;
    setIsOpen(false);
    await switchCurrentTrackSource(sourceId);
  };

  const handleDownloadFlac = async (e: React.MouseEvent) => {
    e.stopPropagation();
    if (!currentTrack || flacStatus === 'downloading' || isLiveRadio) return;
    if (localFlacMatch) {
      const { toast } = await import('sonner');
      toast.success('Already saved as Local FLAC');
      return;
    }
    const trackKey = getTrackId(currentTrack) || currentTrack.providerTrackId || currentTrack.id;
    const progressStore = useDownloadProgressStore.getState();
    setFlacStatus('downloading');
    if (trackKey) {
      progressStore.setProgress({
        trackId: trackKey,
        kind: 'flac',
        bytesDownloaded: 0,
        totalBytes: 0,
        percent: 0,
      });
    }
    try {
      const { toast } = await import('sonner');
      const res = await downloadTrackAsFlac(currentTrack);
      if (res.ok) {
        await progressStore.refreshFlacIndex();
        setFlacStatus('saved');
        toast.success('Saved FLAC to Downloads');
        setTimeout(() => setFlacStatus('idle'), 3000);
      } else {
        setFlacStatus('idle');
        toast.error(res.error || 'Could not download FLAC for this song');
      }
    } catch {
      setFlacStatus('idle');
    } finally {
      if (trackKey) progressStore.clearProgress(trackKey);
    }
  };

  return (
    <div className={`relative ${className}`} ref={containerRef}>
      {/* Trigger Button (Strict Monochrome + Decoder-Verified Quality Readout) */}
      <button
        onClick={() => setIsOpen(!isOpen)}
        className="flex items-center gap-1.5 px-2.5 py-1 rounded-full text-[11px] font-medium border transition-all duration-200 hover:bg-white/15 active:scale-95 cursor-pointer bg-white/[0.07] text-zinc-200 border-white/15 select-none shadow-sm tracking-wide"
        title={isLiveRadio ? 'Live Radio Stream' : 'Audio Source & Available Services (Click to Switch)'}
      >
        <span className="w-1.5 h-1.5 rounded-full bg-zinc-300" />
        <span className="truncate max-w-[110px]">{currentDisplayLabel}</span>
        {verifiedBadgeText && !isLiveRadio && (
          <span className="hidden sm:inline text-[10px] text-zinc-400 font-mono truncate max-w-[125px]">
            · {verifiedBadgeText}
          </span>
        )}
        <ChevronUp className={`w-3 h-3 text-zinc-400 transition-transform duration-200 ${isOpen ? 'rotate-180' : ''}`} />
      </button>

      {/* Upward Liquid Glass Popover */}
      <AnimatePresence>
        {isOpen && (
          <motion.div
            initial={{ opacity: 0, y: 10, scale: 0.95 }}
            animate={{ opacity: 1, y: 0, scale: 1 }}
            exit={{ opacity: 0, y: 10, scale: 0.95 }}
            transition={{ duration: 0.15, ease: 'easeOut' }}
            className="absolute bottom-full mb-2 right-0 sm:right-auto sm:left-1/2 sm:-translate-x-1/2 w-72 rounded-2xl p-3 bg-zinc-950/95 border border-white/15 shadow-2xl z-50 text-white backdrop-blur-2xl select-none"
            style={{
              WebkitBackdropFilter: 'blur(32px) saturate(160%)',
              backdropFilter: 'blur(32px) saturate(160%)',
            }}
          >
            {/* Header */}
            <div className="flex items-center justify-between pb-2 mb-2 border-b border-white/10">
              <div className="flex items-center gap-1.5 min-w-0">
                <Radio className="w-3.5 h-3.5 text-zinc-300 shrink-0" />
                <span className="text-xs font-bold tracking-tight">Audio Sources</span>
                {verifiedBadgeText && !isLiveRadio && (
                  <span className="text-[10px] font-mono text-zinc-400 truncate">
                    · {verifiedBadgeText}
                  </span>
                )}
              </div>
              <div className="flex items-center gap-1">
                {!isLiveRadio && !effectiveOfflineMode && (
                  <button
                    onClick={handleManualProbe}
                    disabled={isProbing}
                    className="p-1 rounded-md text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
                    title="Check available sources for this song"
                  >
                    <RefreshCcw className={`w-3 h-3 ${isProbing ? 'animate-spin text-white' : ''}`} />
                  </button>
                )}
                <button
                  onClick={() => {
                    setIsOpen(false);
                    openSettingsModal();
                  }}
                  className="p-1 rounded-md text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
                  title="Audio Settings"
                >
                  <Settings className="w-3 h-3" />
                </button>
              </div>
            </div>

            {/* List of Probed Available Sources */}
            <div className="space-y-1.5 max-h-56 overflow-y-auto pr-0.5">
              {isLiveRadio ? (
                <div className="w-full flex items-center justify-between p-2.5 rounded-xl bg-emerald-500/15 border border-emerald-500/30 text-white">
                  <div className="flex items-center gap-2 min-w-0">
                    <div className="w-7 h-7 rounded-lg flex items-center justify-center bg-emerald-500/20 text-emerald-400 shrink-0">
                      <Radio className="w-3.5 h-3.5 animate-pulse" />
                    </div>
                    <div className="min-w-0">
                      <p className="text-xs font-semibold truncate leading-tight">Live Radio Broadcast</p>
                      <p className="text-[10px] text-zinc-400 leading-tight mt-0.5">Continuous live stream</p>
                    </div>
                  </div>
                  <Check className="w-3.5 h-3.5 text-emerald-400 shrink-0" />
                </div>
              ) : availableSourcesForCurrentTrack && availableSourcesForCurrentTrack.length > 0 ? (
                (() => {
                  const displayedSources = [...availableSourcesForCurrentTrack];
                  const addonIdx = displayedSources.findIndex((s) => s.id === 'lossless_addon');
                  if (hasConfiguredLossless && !effectiveOfflineMode && outputSupportsLossless) {
                    const addonEntry: TrackAvailableSource = {
                      id: 'lossless_addon',
                      label: 'Lossless Server',
                      qualityTag:
                        externalLosslessQuality === 'LOSSLESS'
                          ? 'Lossless • FLAC'
                          : 'High • 320 kbps',
                      name: 'Lossless Server',
                      quality:
                        externalLosslessQuality === 'LOSSLESS'
                          ? 'Lossless • FLAC'
                          : 'High • 320 kbps',
                      latencyMs: 180,
                    };
                    if (addonIdx >= 0) displayedSources[addonIdx] = addonEntry;
                    else displayedSources.push(addonEntry);
                  } else if (addonIdx >= 0) {
                    displayedSources.splice(addonIdx, 1);
                  }

                  return displayedSources.map((source: TrackAvailableSource) => {
                  const curSourceId = activeStreamIdentity?.sourceId;
                  const isActive = curSourceId
                    ? curSourceId === source.id
                    : (activeStreamSource && activeStreamSource.toLowerCase().includes(source.id.toLowerCase())) ||
                      (source.id === 'studio_hd' && (activeStreamSource === 'YouTube' || activeStreamSource === 'Studio HD' || activeStreamSource?.includes('YouTube'))) ||
                      (source.id === 'direct_320k' && activeStreamSource?.includes('JioSaavn')) ||
                      (source.id === 'lossless_addon' && activeStreamSource?.includes('Lossless')) ||
                      (source.id === 'opensubsonic' && activeStreamSource?.includes('OpenSubsonic')) ||
                      (source.id === 'offline' && activeStreamSource?.includes('Offline')) ||
                      (source.id === 'soundcloud' && activeStreamSource?.includes('SoundCloud')) ||
                      (source.id === 'bandcamp' && activeStreamSource?.includes('Bandcamp')) ||
                      (source.id === 'archive' && activeStreamSource?.includes('Archive'));

                  return (
                    <button
                      key={source.id}
                      onClick={() => handleSelectSource(source.id)}
                      className={`w-full flex items-center justify-between p-2 rounded-xl text-left transition-all cursor-pointer ${
                        isActive
                          ? 'bg-white/15 border border-white/25 text-white'
                          : 'bg-white/[0.03] hover:bg-white/[0.08] border border-white/5 text-zinc-300 hover:text-white'
                      }`}
                    >
                      <div className="flex items-center gap-2 min-w-0">
                        <div
                          className={`w-7 h-7 rounded-lg flex items-center justify-center shrink-0 ${
                            isActive ? 'bg-white/20 text-white' : 'bg-white/10 text-zinc-400'
                          }`}
                        >
                          {source.id === 'direct_320k' ? (
                            <Zap className="w-3.5 h-3.5" />
                          ) : (
                            <Music2 className="w-3.5 h-3.5" />
                          )}
                        </div>
                        <div className="min-w-0">
                          <p className="text-xs font-semibold truncate leading-tight">{source.name || source.label}</p>
                          <p className="text-[10px] text-zinc-400 leading-tight mt-0.5">{source.quality || source.qualityTag}</p>
                        </div>
                      </div>

                      <div className="flex items-center gap-1.5 shrink-0 ml-2">
                        {isActive && <Check className="w-3.5 h-3.5 text-white" />}
                      </div>
                    </button>
                  );
                });
                })()
              ) : (
                // Default sources while probing
                <>
                  <button
                    onClick={() => handleSelectSource('studio_hd')}
                    className="w-full flex items-center justify-between p-2 rounded-xl text-left bg-emerald-500/15 border border-emerald-500/30 text-white cursor-pointer"
                  >
                    <div className="flex items-center gap-2 min-w-0">
                      <div className="w-7 h-7 rounded-lg flex items-center justify-center bg-emerald-500/20 text-emerald-400 shrink-0">
                        <Music2 className="w-3.5 h-3.5" />
                      </div>
                      <div className="min-w-0">
                        <p className="text-xs font-semibold truncate">YouTube Music</p>
                        <p className="text-[10px] text-zinc-400">High Definition Audio</p>
                      </div>
                    </div>
                    <Check className="w-3.5 h-3.5 text-emerald-400 shrink-0" />
                  </button>

                  <button
                    onClick={() => handleSelectSource('direct_320k')}
                    className="w-full flex items-center justify-between p-2 rounded-xl text-left bg-white/[0.03] hover:bg-white/[0.08] border border-white/5 text-zinc-300 hover:text-white cursor-pointer"
                  >
                    <div className="flex items-center gap-2 min-w-0">
                      <div className="w-7 h-7 rounded-lg flex items-center justify-center bg-white/10 text-zinc-400 shrink-0">
                        <Zap className="w-3.5 h-3.5" />
                      </div>
                      <div className="min-w-0">
                        <p className="text-xs font-semibold truncate">JioSaavn Direct</p>
                        <p className="text-[10px] text-zinc-400">Direct 320 kbps Stream</p>
                      </div>
                    </div>
                  </button>

                  {hasConfiguredLossless && (
                    <button
                      onClick={() => handleSelectSource('lossless_addon')}
                      className="w-full flex items-center justify-between p-2 rounded-xl text-left bg-white/[0.03] hover:bg-white/[0.08] border border-white/5 text-zinc-300 hover:text-white cursor-pointer"
                    >
                      <div className="flex items-center gap-2 min-w-0">
                        <div className="w-7 h-7 rounded-lg flex items-center justify-center bg-white/10 text-zinc-400 shrink-0">
                          <Sparkles className="w-3.5 h-3.5" />
                        </div>
                        <div className="min-w-0">
                          <p className="text-xs font-semibold truncate">Lossless Server</p>
                          <p className="text-[10px] text-zinc-400">
                            {externalLosslessQuality === 'LOSSLESS' ? 'Lossless • FLAC' : 'High • 320 kbps'}
                          </p>
                        </div>
                      </div>
                    </button>
                  )}
                </>
              )}
            </div>

            {/* Download FLAC Action (Visible When External Server Is Configured) */}
            {!isLiveRadio && !isLocalFlac && !effectiveOfflineMode && hasConfiguredLossless && (
              <div className="mt-2 pt-2 border-t border-white/10">
                <button
                  type="button"
                  onClick={handleDownloadFlac}
                  disabled={flacStatus === 'downloading'}
                  title="Download this track in FLAC to your Downloads folder"
                  className={`w-full flex items-center justify-between px-2.5 py-2 rounded-xl text-xs font-semibold transition-all cursor-pointer disabled:opacity-65 ${
                    flacStatus === 'saved'
                      ? 'bg-white/15 border border-white/25 text-white'
                      : 'bg-white/10 hover:bg-white/15 border border-white/15 text-zinc-100'
                  }`}
                >
                  <span className="flex items-center gap-2">
                    {flacStatus === 'downloading' ? (
                      <Loader2 className="w-3.5 h-3.5 animate-spin text-zinc-300" />
                    ) : flacStatus === 'saved' ? (
                      <Check className="w-3.5 h-3.5 text-white" />
                    ) : (
                      <Download className="w-3.5 h-3.5 text-zinc-300" />
                    )}
                    <span>
                      {flacStatus === 'downloading' || activeProgress?.kind === 'flac'
                        ? activeProgress?.kind === 'flac'
                          ? `FLAC ${formatDownloadMegabytes(activeProgress.bytesDownloaded, activeProgress.totalBytes)}`
                          : 'Downloading...'
                        : flacStatus === 'saved' || localFlacMatch
                        ? 'Local FLAC Saved'
                        : 'Download FLAC'}
                    </span>
                  </span>
                  <span className="text-[10px] font-medium text-zinc-400">FLAC</span>
                </button>
              </div>
            )}

            {/* Footer Tip */}
            <div className="mt-2 pt-2 border-t border-white/5 flex items-center justify-between text-[10px] text-zinc-400 px-0.5">
              <span>Switch audio sources instantly</span>
              <button
                onClick={() => {
                  setIsOpen(false);
                  openSettingsModal();
                }}
                className="text-zinc-200 hover:underline cursor-pointer font-medium"
              >
                Settings
              </button>
            </div>
          </motion.div>
        )}
      </AnimatePresence>
    </div>
  );
}
