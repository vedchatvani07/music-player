'use client';

import React from 'react';
import { motion } from 'framer-motion';
import { useAudioPlayer } from '../../hooks/useAudioPlayer';
import { usePlayerStore } from '../../store/usePlayerStore';
import { FluidWavyProgressBar } from './FluidWavyProgressBar';

export function NowPlayingProgressBar({
  isExiting,
  lyrics,
}: {
  isExiting: boolean;
  lyrics?: Array<{ text: string; start: number; end: number }>;
}) {
  const { seek } = useAudioPlayer();
  const isPlaying = usePlayerStore((s) => s.isPlaying);

  return (
    <motion.div
      initial={{ opacity: 0, y: 50, scaleX: 0.88 }}
      animate={isExiting ? { opacity: 0, y: 60, scaleX: 0.85 } : { opacity: 1, y: 0, scaleX: 1 }}
      transition={{ type: 'spring', stiffness: 380, damping: 25, delay: isExiting ? 0 : 0.18 }}
      className="w-full max-w-[540px] mx-auto mt-4 px-2 select-none"
    >
      <FluidWavyProgressBar
        onSeek={seek}
        isPlaying={isPlaying}
        height={34}
        compact={false}
        showTimeLabels={true}
        lyrics={lyrics}
      />
    </motion.div>
  );
}
