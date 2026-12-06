'use client';

import React, { useState } from 'react';
import { X, Folder, RefreshCw, FolderSearch, Music, Check, HardDrive } from 'lucide-react';
import { useLocalMusicStore } from '../../store/useLocalMusicStore';
import { motion, AnimatePresence } from 'framer-motion';

interface LocalFolderImportModalProps {
  isOpen: boolean;
  onClose: () => void;
}

export function LocalFolderImportModal({ isOpen, onClose }: LocalFolderImportModalProps) {
  const { folderPath, setFolderPath, pickFolder, scanFolder, isScanning, tracks } = useLocalMusicStore();
  const [inputPath, setInputPath] = useState(folderPath);

  if (!isOpen) return null;

  const handleBrowse = async () => {
    const picked = await pickFolder();
    if (picked) {
      setInputPath(picked);
    }
  };

  const handleScan = async (e?: React.FormEvent) => {
    if (e) e.preventDefault();
    if (!inputPath.trim()) return;
    setFolderPath(inputPath.trim());
    await scanFolder(inputPath.trim());
  };

  return (
    <AnimatePresence>
      <div className="fixed inset-0 z-50 flex items-center justify-center p-4 bg-black/75 backdrop-blur-md">
        <motion.div
          initial={{ opacity: 0, scale: 0.95, y: 15 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.95, y: 15 }}
          transition={{ duration: 0.2 }}
          className="relative w-full max-w-lg max-w-[92vw] max-h-[85vh] overflow-y-auto p-5 sm:p-6 rounded-3xl bg-zinc-900/95 border border-white/10 shadow-2xl select-none"
        >
          {/* Header */}
          <div className="flex items-start justify-between mb-5">
            <div className="flex items-center gap-3">
              <div className="p-2.5 rounded-2xl bg-emerald-500/20 text-emerald-400 border border-emerald-500/30">
                <HardDrive className="w-6 h-6" />
              </div>
              <div>
                <h2 className="text-xl font-bold text-white tracking-tight">Local Music Importer</h2>
                <p className="text-xs text-zinc-400 mt-0.5">
                  Point MELØ to your offline music folder (.mp3, .flac, .wav)
                </p>
              </div>
            </div>
            <button
              onClick={onClose}
              className="p-2 text-zinc-400 hover:text-white rounded-full hover:bg-white/10 transition-colors cursor-pointer"
            >
              <X className="w-5 h-5" />
            </button>
          </div>

          {/* Form */}
          <form onSubmit={handleScan} className="space-y-4">
            <div className="space-y-1.5">
              <label className="text-xs font-semibold text-zinc-300">Music Directory Path</label>
              <div className="flex items-center gap-2">
                <input
                  type="text"
                  value={inputPath}
                  onChange={(e) => setInputPath(e.target.value)}
                  placeholder="e.g. C:\Users\VED\Music"
                  className="flex-1 px-4 py-2.5 text-xs text-white bg-black/40 border border-white/10 rounded-xl focus:outline-none focus:border-emerald-500/60 focus:ring-1 focus:ring-emerald-500/60 transition-all font-mono"
                />
                <button
                  type="button"
                  onClick={handleBrowse}
                  className="px-3.5 py-2.5 bg-white/10 hover:bg-white/20 text-white rounded-xl text-xs font-medium flex items-center gap-1.5 transition-all active:scale-95 cursor-pointer shrink-0"
                  title="Browse local folders"
                >
                  <Folder className="w-4 h-4 text-emerald-400" />
                  <span>Browse</span>
                </button>
              </div>
            </div>

            {/* Quick Paths */}
            <div className="flex flex-wrap items-center gap-2 pt-1">
              <span className="text-[10px] text-zinc-400 font-semibold uppercase tracking-wider">Presets:</span>
              <button
                type="button"
                onClick={() => setInputPath('C:\\Users\\VED\\Music')}
                className="px-2.5 py-1 text-[11px] rounded-lg bg-white/5 hover:bg-white/10 text-zinc-300 transition-colors cursor-pointer"
              >
                C:\Users\VED\Music
              </button>
              <button
                type="button"
                onClick={() => setInputPath('D:\\Music')}
                className="px-2.5 py-1 text-[11px] rounded-lg bg-white/5 hover:bg-white/10 text-zinc-300 transition-colors cursor-pointer"
              >
                D:\Music
              </button>
            </div>

            {/* Scan Results / Status Preview */}
            {tracks.length > 0 && (
              <div className="p-3.5 rounded-2xl bg-emerald-950/30 border border-emerald-500/20 space-y-2">
                <div className="flex items-center justify-between text-xs">
                  <div className="flex items-center gap-2 text-emerald-300 font-semibold">
                    <Check className="w-4 h-4 text-emerald-400" />
                    <span>{tracks.length} local audio files ready in library</span>
                  </div>
                  <span className="text-[11px] text-zinc-400 font-mono">100% Offline</span>
                </div>
                <div className="max-h-28 overflow-y-auto space-y-1 pr-1 custom-scrollbar">
                  {tracks.slice(0, 5).map((t, idx) => (
                    <div key={idx} className="flex items-center justify-between text-[11px] text-zinc-400 py-0.5">
                      <span className="truncate max-w-[260px] text-zinc-200 inline-flex items-center gap-1.5">
                        <Music className="w-3 h-3 text-emerald-400 shrink-0" />
                        <span className="truncate">{t.title}</span>
                      </span>
                      <span className="text-zinc-400 shrink-0">{t.artist}</span>
                    </div>
                  ))}
                  {tracks.length > 5 && (
                    <p className="text-[10px] text-zinc-400 italic text-center pt-1">
                      + {tracks.length - 5} more offline tracks
                    </p>
                  )}
                </div>
              </div>
            )}

            {/* Actions */}
            <div className="flex items-center justify-end gap-3 pt-3">
              <button
                type="button"
                onClick={onClose}
                className="px-4 py-2 text-xs font-semibold text-zinc-400 hover:text-white transition-colors cursor-pointer"
              >
                Cancel
              </button>
              <button
                type="submit"
                disabled={isScanning || !inputPath.trim()}
                className="px-5 py-2.5 rounded-full bg-emerald-500 hover:bg-emerald-400 disabled:opacity-50 text-black font-bold text-xs flex items-center gap-2 shadow-lg shadow-emerald-500/25 transition-all active:scale-95 cursor-pointer"
              >
                {isScanning ? (
                  <>
                    <RefreshCw className="w-4 h-4 animate-spin" />
                    <span>Scanning Files...</span>
                  </>
                ) : (
                  <>
                    <FolderSearch className="w-4 h-4" />
                    <span>Scan & Import Music</span>
                  </>
                )}
              </button>
            </div>
          </form>
        </motion.div>
      </div>
    </AnimatePresence>
  );
}
