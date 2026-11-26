import React from 'react';
import { getCurrentWindow } from '@tauri-apps/api/window';
import { X, Minus, Square } from 'lucide-react';

const appWindow = getCurrentWindow();

export const Titlebar: React.FC = () => {
  return (
    <div
      className="h-9 select-none flex justify-between items-center bg-zinc-950 text-white fixed top-0 left-0 right-0 z-[9999] border-b border-white/5"
      onPointerDown={(e) => {
        if (e.isPrimary && e.button === 0) {
          appWindow.startDragging();
        }
      }}
      onDoubleClick={() => appWindow.toggleMaximize()}
    >
      <div className="flex items-center pl-3 w-full h-full pointer-events-none">
        <span className="font-heading font-black text-xs tracking-widest text-primary flex items-center gap-2">
          <img src="/logo.png" alt="MELØ" className="w-4 h-4 object-contain" />
          MELØ
        </span>
      </div>
      <div className="flex items-center h-full">
        <div
          className="inline-flex justify-center items-center w-11 h-full hover:bg-white/10 transition-colors cursor-pointer"
          onClick={() => appWindow.minimize()}
        >
          <Minus className="w-3.5 h-3.5" />
        </div>
        <div
          className="inline-flex justify-center items-center w-11 h-full hover:bg-white/10 transition-colors cursor-pointer"
          onClick={() => appWindow.toggleMaximize()}
        >
          <Square className="w-3 h-3" />
        </div>
        <div
          className="inline-flex justify-center items-center w-11 h-full hover:bg-red-500 hover:text-white transition-colors cursor-pointer"
          onClick={() => appWindow.close()}
        >
          <X className="w-3.5 h-3.5" />
        </div>
      </div>
    </div>
  );
};
