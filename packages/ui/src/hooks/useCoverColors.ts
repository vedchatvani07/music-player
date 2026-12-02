import { useState, useEffect } from 'react';
import { extractAlbumColors, NEUTRAL_FALLBACK_COLORS } from '../lib/colorExtractor';

/**
 * Extracts dominant glowing colors from an album cover image using the unified
 * smart color extractor (with dark chromatic cluster support + B&W white/silver fallback).
 */
export function useCoverColors(imageUrl?: string | null): [string, string] | null {
  const [colors, setColors] = useState<[string, string] | null>(
    imageUrl ? null : NEUTRAL_FALLBACK_COLORS
  );

  useEffect(() => {
    if (!imageUrl) {
      setColors(NEUTRAL_FALLBACK_COLORS);
      return;
    }

    let isMounted = true;
    extractAlbumColors(imageUrl)
      .then((palette) => {
        if (isMounted) setColors(palette);
      })
      .catch(() => {
        if (isMounted) setColors(NEUTRAL_FALLBACK_COLORS);
      });

    return () => {
      isMounted = false;
    };
  }, [imageUrl]);

  return colors;
}
