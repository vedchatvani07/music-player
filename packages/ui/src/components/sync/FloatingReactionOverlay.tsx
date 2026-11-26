'use client';

import React from 'react';
import { motion, AnimatePresence } from 'framer-motion';
import { useListenTogetherStore } from '../../store/useListenTogetherStore';

export function FloatingReactionOverlay() {
  const { reactions } = useListenTogetherStore();

  return (
    <div className="fixed inset-0 pointer-events-none z-50 overflow-hidden">
      <AnimatePresence>
        {reactions.map((r) => {
          // Spread across random horizontal slots (60% to 90% of screen width)
          const randomX = 65 + ((r.id.charCodeAt(0) * 17) % 30);
          const wobble = ((r.id.charCodeAt(1) % 40) - 20);

          return (
            <motion.div
              key={r.id}
              initial={{
                opacity: 0,
                scale: 0.4,
                x: `${randomX}vw`,
                y: '85vh',
              }}
              animate={{
                opacity: [0, 1, 1, 0],
                scale: [0.4, 1.4, 1.2, 0.8],
                x: [`${randomX}vw`, `${randomX + wobble * 0.5}vw`, `${randomX - wobble}vw`],
                y: '20vh',
              }}
              exit={{ opacity: 0 }}
              transition={{
                duration: 2.4,
                ease: 'easeOut',
              }}
              className="absolute flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-zinc-900/90 border border-amber-500/30 shadow-2xl backdrop-blur-md"
            >
              <span className="text-2xl select-none filter drop-shadow-md">{r.emoji}</span>
              <span className="text-xs font-semibold text-zinc-300 select-none">
                {r.sender}
              </span>
            </motion.div>
          );
        })}
      </AnimatePresence>
    </div>
  );
}
