-- Additive migration 0004: Cleanly end collaborative playlists and revoke old invite codes
ALTER TABLE collab_playlists ADD COLUMN status TEXT NOT NULL DEFAULT 'active';
ALTER TABLE collab_playlists ADD COLUMN ended_at INTEGER;
