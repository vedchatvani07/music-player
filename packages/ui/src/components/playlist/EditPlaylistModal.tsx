'use client';

import React, { useState, useEffect } from 'react';
import { createPortal } from 'react-dom';
import { X, GripVertical, ChevronUp, ChevronDown, Trash2, Loader2, Save, Music2 } from 'lucide-react';
import { PlaylistCover } from '../ui/PlaylistCover';
import { Track, getTrackArt } from '../../store/usePlayerStore';
import api from '../../lib/api';
import { isTauriEnvironment, sqliteSavePlaylist, sqliteSetPlaylistTracks } from '../../lib/sqliteBridge';
import { toast } from 'sonner';

interface EditPlaylistModalProps {
  isOpen: boolean;
  onClose: () => void;
  playlist: {
    _id?: string;
    id?: string;
    name: string;
    description?: string;
    coverImage?: string;
    tracks?: Track[];
  };
  onSuccess: () => void;
}

export function EditPlaylistModal({
  isOpen,
  onClose,
  playlist,
  onSuccess,
}: EditPlaylistModalProps) {
  const [name, setName] = useState(playlist.name || '');
  const [description, setDescription] = useState(playlist.description || '');
  const [coverImage, setCoverImage] = useState(playlist.coverImage || '');
  const [tracks, setTracks] = useState<Track[]>(playlist.tracks || []);
  const [draggedIndex, setDraggedIndex] = useState<number | null>(null);
  const [dragOverIndex, setDragOverIndex] = useState<number | null>(null);
  const [isSaving, setIsSaving] = useState(false);
  const [mounted, setMounted] = useState(false);

  useEffect(() => {
    setMounted(true);
  }, []);

  useEffect(() => {
    if (isOpen) {
      setName(playlist.name || '');
      setDescription(playlist.description || '');
      setCoverImage(playlist.coverImage || '');
      setTracks(playlist.tracks || []);
    }
  }, [isOpen, playlist]);

  if (!isOpen || !mounted) return null;

  // ── Option C: Step Arrows Reordering ─────────────────────────────────────
  const moveTrack = (from: number, to: number) => {
    if (to < 0 || to >= tracks.length || from === to) return;
    const updated = [...tracks];
    const [movedItem] = updated.splice(from, 1);
    updated.splice(to, 0, movedItem);
    setTracks(updated);
  };

  const removeTrack = (index: number) => {
    setTracks(tracks.filter((_, idx) => idx !== index));
  };

  // ── Drag and Drop Handlers ───────────────────────────────────────────────
  const handleDragStart = (e: React.DragEvent, index: number) => {
    setDraggedIndex(index);
    e.dataTransfer.effectAllowed = 'move';
  };

  const handleDragOver = (e: React.DragEvent, index: number) => {
    e.preventDefault();
    e.dataTransfer.dropEffect = 'move';
    if (dragOverIndex !== index) {
      setDragOverIndex(index);
    }
  };

  const handleDrop = (e: React.DragEvent, targetIndex: number) => {
    e.preventDefault();
    if (draggedIndex !== null && draggedIndex !== targetIndex) {
      moveTrack(draggedIndex, targetIndex);
    }
    setDraggedIndex(null);
    setDragOverIndex(null);
  };

  const handleDragEnd = () => {
    setDraggedIndex(null);
    setDragOverIndex(null);
  };

  const handleImageUpload = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;

    const reader = new FileReader();
    reader.onload = (event) => {
      const img = new Image();
      img.onload = () => {
        const canvas = document.createElement('canvas');
        const MAX_SIZE = 512;
        let width = img.width;
        let height = img.height;

        if (width > height) {
          if (width > MAX_SIZE) {
            height *= (MAX_SIZE / width);
            width = MAX_SIZE;
          }
        } else {
          if (height > MAX_SIZE) {
            width *= (MAX_SIZE / height);
            height = MAX_SIZE;
          }
        }

        canvas.width = width;
        canvas.height = height;
        const ctx = canvas.getContext('2d');
        if (ctx) {
          ctx.drawImage(img, 0, 0, width, height);
          const dataUrl = canvas.toDataURL('image/jpeg', 0.85);
          setCoverImage(dataUrl);
        }
      };
      if (event.target?.result) {
        img.src = event.target.result as string;
      }
    };
    reader.readAsDataURL(file);
  };

  // ── Save Changes (Atomic PUT /playlists/:id and SQLite) ───────────────────
  const handleSave = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!name.trim()) {
      toast.error('Playlist name cannot be empty');
      return;
    }

    const playlistId = playlist._id || playlist.id || '';
    if (!playlistId) return;

    setIsSaving(true);
    let localSuccess = false;
    try {
      if (isTauriEnvironment()) {
        try {
          await sqliteSavePlaylist({ id: playlistId, name: name.trim(), description: description.trim(), coverImage: coverImage.trim() });
          await sqliteSetPlaylistTracks(playlistId, tracks);
          localSuccess = true;
        } catch (localErr) {
          console.warn('[SQLITE] Failed to save playlist locally', localErr);
        }
      }

      try {
        await api.put(`/playlists/${playlistId}`, {
          name: name.trim(),
          description: description.trim(),
          coverImage: coverImage.trim(),
          tracks,
        });
      } catch (apiErr: any) {
        if (!localSuccess) throw apiErr;
      }

      toast.success('Playlist updated successfully');
      onSuccess();
      onClose();
    } catch (err: any) {
      toast.error(err.response?.data?.message || 'Failed to update playlist');
    } finally {
      setIsSaving(false);
    }
  };

  const modalContent = (
    <div className="fixed inset-0 z-50 flex items-center justify-center p-4 sm:p-6 bg-black/80 backdrop-blur-md animate-in fade-in duration-200">
      <div
        className="relative w-full max-w-xl max-h-[85vh] bg-zinc-950/95 border border-white/10 rounded-2xl shadow-2xl flex flex-col overflow-hidden animate-in zoom-in-95 duration-200"
        onClick={(e) => e.stopPropagation()}
      >
        {/* Header */}
        <div className="flex items-center justify-between px-6 py-4 border-b border-white/10 shrink-0">
          <h2 className="text-xl font-bold text-white">Edit Playlist</h2>
          <button
            onClick={onClose}
            className="p-1 rounded-full text-muted-foreground hover:text-white hover:bg-white/10 transition-colors"
          >
            <X className="w-5 h-5" />
          </button>
        </div>

        {/* Content Form */}
        <form onSubmit={handleSave} className="flex-1 flex flex-col min-h-0 overflow-hidden">
          <div className="flex-1 overflow-y-auto p-6 space-y-6">
            {/* Metadata Row: Cover Preview + Inputs */}
            <div className="flex flex-col sm:flex-row gap-6 items-start">
              <div className="flex flex-col items-center gap-2 shrink-0">
                {coverImage.trim() ? (
                  <img src={coverImage.trim()} alt="Cover Preview" className="w-32 h-32 rounded-xl shadow-lg object-cover" />
                ) : (
                  <PlaylistCover tracks={tracks} className="w-32 h-32 rounded-xl shadow-lg" />
                )}
                <span className="text-[11px] text-muted-foreground">{coverImage.trim() ? 'Custom Cover' : 'Dynamic Cover'}</span>
              </div>

              <div className="flex-1 w-full space-y-4">
                <div>
                  <label className="block text-xs font-semibold uppercase tracking-wider text-muted-foreground mb-1.5">
                    Playlist Name
                  </label>
                  <input
                    type="text"
                    value={name}
                    onChange={(e) => setName(e.target.value)}
                    placeholder="My Playlist"
                    required
                    className="w-full px-4 py-2.5 rounded-xl bg-white/5 border border-white/10 text-white placeholder-muted-foreground focus:outline-none focus:border-primary/50 text-sm transition-colors"
                  />
                </div>

                <div>
                  <label className="block text-xs font-semibold uppercase tracking-wider text-muted-foreground mb-1.5">
                    Description
                  </label>
                  <textarea
                    value={description}
                    onChange={(e) => setDescription(e.target.value)}
                    placeholder="Add an optional description"
                    rows={2}
                    className="w-full px-4 py-2.5 rounded-xl bg-white/5 border border-white/10 text-white placeholder-muted-foreground focus:outline-none focus:border-primary/50 text-sm transition-colors resize-none"
                  />
                </div>

                <div>
                  <label className="block text-xs font-semibold uppercase tracking-wider text-muted-foreground mb-1.5">
                    Cover Image URL or Upload
                  </label>
                  <div className="flex gap-2 items-center">
                    <input
                      type="text"
                      value={coverImage}
                      onChange={(e) => setCoverImage(e.target.value)}
                      placeholder="https://... or base64"
                      className="flex-1 min-w-0 px-4 py-2.5 rounded-xl bg-white/5 border border-white/10 text-white placeholder-muted-foreground focus:outline-none focus:border-primary/50 text-sm transition-colors"
                    />
                    <input
                      type="file"
                      accept="image/*"
                      id="cover-upload"
                      className="hidden"
                      onChange={handleImageUpload}
                    />
                    <label
                      htmlFor="cover-upload"
                      className="px-4 py-2.5 rounded-xl bg-white/10 hover:bg-white/20 border border-white/10 text-white font-semibold text-sm transition-colors cursor-pointer shrink-0"
                    >
                      Upload
                    </label>
                  </div>
                </div>
              </div>
            </div>

            {/* Track Reordering Section (Option C) */}
            <div className="space-y-3 pt-2">
              <div className="flex items-center justify-between">
                <div>
                  <h3 className="text-sm font-semibold text-white">Reorder Tracks</h3>
                  <p className="text-xs text-muted-foreground">
                    Drag tracks using the handle, or click the arrows to move up/down.
                  </p>
                </div>
                <span className="text-xs text-muted-foreground font-mono">
                  {tracks.length} track{tracks.length !== 1 ? 's' : ''}
                </span>
              </div>

              {/* Scrollable Track Reorder List */}
              <div className="space-y-1.5 max-h-60 overflow-y-auto pr-1 select-none scrollbar-thin scrollbar-thumb-white/10">
                {tracks.length > 0 ? (
                  tracks.map((track, idx) => {
                    const isDragging = draggedIndex === idx;
                    const isDragOver = dragOverIndex === idx;
                    const trackArt = getTrackArt(track);

                    return (
                      <div
                        key={`${track.providerTrackId || track.id || idx}`}
                        draggable
                        onDragStart={(e) => handleDragStart(e, idx)}
                        onDragOver={(e) => handleDragOver(e, idx)}
                        onDrop={(e) => handleDrop(e, idx)}
                        onDragEnd={handleDragEnd}
                        className={`flex items-center gap-3 px-3 py-2 rounded-xl bg-white/5 border transition-all duration-150 ${
                          isDragging ? 'opacity-40 border-primary/50 scale-[0.98]' : 'border-white/5'
                        } ${
                          isDragOver ? 'border-primary bg-primary/10' : 'hover:bg-white/10'
                        }`}
                      >
                        {/* Drag Handle */}
                        <div
                          className="cursor-grab active:cursor-grabbing text-muted-foreground hover:text-white p-1"
                          title="Drag to reorder"
                        >
                          <GripVertical className="w-4 h-4" />
                        </div>

                        {/* Track Position */}
                        <span className="text-xs font-mono text-muted-foreground w-5 text-center shrink-0">
                          {idx + 1}
                        </span>

                        {/* Track Art Thumbnail */}
                        <div className="w-9 h-9 rounded-md overflow-hidden bg-white/10 shrink-0">
                          {trackArt ? (
                            <img src={trackArt} alt={track.title} className="w-full h-full object-cover" />
                          ) : (
                            <div className="w-full h-full bg-white/5 flex items-center justify-center">
                              <Music2 className="w-3.5 h-3.5 text-zinc-500" />
                            </div>
                          )}
                        </div>

                        {/* Track Details */}
                        <div className="flex-1 min-w-0">
                          <p className="text-xs font-medium text-white truncate">{track.title}</p>
                          <p className="text-[11px] text-muted-foreground truncate">{track.artist}</p>
                        </div>

                        {/* Option C Stepper Controls: Up / Down Arrows */}
                        <div className="flex items-center gap-1">
                          <button
                            type="button"
                            onClick={() => moveTrack(idx, idx - 1)}
                            disabled={idx === 0}
                            className="p-1 rounded text-muted-foreground hover:text-white disabled:opacity-25 disabled:cursor-not-allowed hover:bg-white/10"
                            title="Move Up"
                          >
                            <ChevronUp className="w-4 h-4" />
                          </button>
                          <button
                            type="button"
                            onClick={() => moveTrack(idx, idx + 1)}
                            disabled={idx === tracks.length - 1}
                            className="p-1 rounded text-muted-foreground hover:text-white disabled:opacity-25 disabled:cursor-not-allowed hover:bg-white/10"
                            title="Move Down"
                          >
                            <ChevronDown className="w-4 h-4" />
                          </button>
                          <button
                            type="button"
                            onClick={() => removeTrack(idx)}
                            className="p-1 rounded text-muted-foreground hover:text-rose-400 hover:bg-rose-500/10 transition-colors ml-1"
                            title="Remove from playlist"
                          >
                            <Trash2 className="w-4 h-4" />
                          </button>
                        </div>
                      </div>
                    );
                  })
                ) : (
                  <div className="text-center py-8 text-xs text-muted-foreground bg-white/[0.02] border border-dashed border-white/10 rounded-xl">
                    No tracks in this playlist.
                  </div>
                )}
              </div>
            </div>
          </div>

          {/* Footer Save / Cancel */}
          <div className="px-6 py-4 border-t border-white/10 bg-zinc-950/90 flex items-center justify-end gap-3 shrink-0">
            <button
              type="button"
              onClick={onClose}
              className="px-4 py-2 rounded-xl text-xs font-semibold text-muted-foreground hover:text-white transition-colors"
            >
              Cancel
            </button>
            <button
              type="submit"
              disabled={isSaving}
              className="flex items-center gap-2 px-6 py-2.5 rounded-xl bg-primary hover:bg-primary/90 text-black text-xs font-semibold shadow-lg hover:scale-105 active:scale-95 transition-all disabled:opacity-50"
            >
              {isSaving ? (
                <>
                  <Loader2 className="w-3.5 h-3.5 animate-spin" />
                  <span>Saving...</span>
                </>
              ) : (
                <>
                  <Save className="w-3.5 h-3.5" />
                  <span>Save Changes</span>
                </>
              )}
            </button>
          </div>
        </form>
      </div>
    </div>
  );

  return createPortal(modalContent, document.body);
}
