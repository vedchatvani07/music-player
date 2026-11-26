'use client';

import React, { useState, useEffect, useRef } from 'react';
import { Pencil, Check } from 'lucide-react';
import { toast } from 'sonner';

import { useRenamePlaylist } from '../../hooks/queries';

export interface EditablePlaylistTitleProps {
  playlistId: string;
  initialTitle: string;
  onUpdateTitle?: (newTitle: string) => void;
}

export function EditablePlaylistTitle({
  playlistId,
  initialTitle,
  onUpdateTitle,
}: EditablePlaylistTitleProps) {
  const [isEditing, setIsEditing] = useState(false);
  const [titleText, setTitleText] = useState(initialTitle);
  const inputRef = useRef<HTMLInputElement>(null);
  const renamePlaylist = useRenamePlaylist();

  useEffect(() => {
    setTitleText(initialTitle);
  }, [initialTitle]);

  useEffect(() => {
    if (isEditing && inputRef.current) {
      inputRef.current.focus();
      inputRef.current.select();
    }
  }, [isEditing]);

  const handleSave = async () => {
    const trimmed = titleText.trim();
    if (!trimmed) {
      setTitleText(initialTitle);
      setIsEditing(false);
      return;
    }

    setIsEditing(false);
    if (trimmed === initialTitle) return;

    try {
      await renamePlaylist.mutateAsync({ playlistId, name: trimmed });
      if (onUpdateTitle) {
        onUpdateTitle(trimmed);
      }
      toast.success('Playlist name updated successfully ✨');
    } catch {
      setTitleText(initialTitle);
      toast.error('Failed to update playlist name');
    }
  };

  return (
    <div className="flex items-center gap-3 group/title">
      {isEditing ? (
        <div className="flex items-center gap-2">
          <input
            ref={inputRef}
            type="text"
            value={titleText}
            onChange={(e) => setTitleText(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter') {
                e.preventDefault();
                handleSave();
              } else if (e.key === 'Escape') {
                setTitleText(initialTitle);
                setIsEditing(false);
              }
            }}
            onBlur={handleSave}
            className="text-2xl sm:text-4xl font-extrabold bg-white/10 border border-primary/60 rounded-xl px-3 py-1 text-white focus:outline-none tracking-tight"
          />
          <button
            type="button"
            onMouseDown={(e) => {
              e.preventDefault();
              handleSave();
            }}
            className="p-1.5 rounded-lg bg-primary text-zinc-950 hover:brightness-110 cursor-pointer"
          >
            <Check className="w-4 h-4"/>
          </button>
        </div>
      ) : (
        <div className="flex items-center gap-3">
          <h1 className="text-2xl sm:text-4xl font-extrabold text-white tracking-tight truncate max-w-xl">
            {initialTitle}
          </h1>
          <button
            type="button"
            onClick={(e) => {
              e.stopPropagation();
              setIsEditing(true);
            }}
            className="opacity-0 group-hover/title:opacity-100 p-2 rounded-full bg-white/10 hover:bg-white/20 text-zinc-300 hover:text-white transition-opacity cursor-pointer"
            title="Edit Playlist Name"
          >
            <Pencil className="w-4 h-4"/>
          </button>
        </div>
      )}
    </div>
  );
}
