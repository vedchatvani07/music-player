export interface KnownAlbumMetadata {
  id: string;
  title: string;
  artist?: string;
  coverUrl?: string;
  thumbnail?: string;
  year?: string;
  provider?: string;
}

const albumMetaCache = new Map<string, KnownAlbumMetadata>();

function setEntry(key: string, value: KnownAlbumMetadata) {
  if (!key) return;
  if (albumMetaCache.size >= 250) {
    const oldest = albumMetaCache.keys().next().value;
    if (oldest) albumMetaCache.delete(oldest);
  }
  albumMetaCache.set(key, value);
}

/**
 * Caches known album metadata before navigating to /album/:id so AlbumPage and the
 * 3-step multi-source album resolver have immediate title/artist/cover hints.
 */
export function rememberAlbumMetadata(meta?: Partial<KnownAlbumMetadata> | null): void {
  if (!meta?.id || !meta?.title) return;
  const normalized: KnownAlbumMetadata = {
    id: String(meta.id).trim(),
    title: meta.title.trim(),
    artist: meta.artist?.trim() || undefined,
    coverUrl: meta.coverUrl || meta.thumbnail || undefined,
    thumbnail: meta.thumbnail || meta.coverUrl || undefined,
    year: meta.year || undefined,
    provider: meta.provider || undefined,
  };

  setEntry(normalized.id, normalized);
  try {
    const decoded = decodeURIComponent(normalized.id);
    if (decoded !== normalized.id) setEntry(decoded, normalized);
  } catch {}
}

export function getRememberedAlbumMetadata(albumId?: string | null): KnownAlbumMetadata | undefined {
  if (!albumId) return undefined;
  const direct = albumMetaCache.get(albumId) || albumMetaCache.get(albumId.trim());
  if (direct) return direct;
  try {
    const decoded = decodeURIComponent(albumId.trim());
    return albumMetaCache.get(decoded);
  } catch {
    return undefined;
  }
}
