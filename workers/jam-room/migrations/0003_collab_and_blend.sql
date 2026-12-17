-- MELO v1.1.0 Collaborative Playlists & Friend Blend (Additive D1 Migration)

CREATE TABLE IF NOT EXISTS collab_playlists (
  id TEXT PRIMARY KEY,
  invite_code TEXT UNIQUE NOT NULL,
  owner_id TEXT NOT NULL,
  name TEXT NOT NULL,
  is_locked INTEGER NOT NULL DEFAULT 0,
  version INTEGER NOT NULL DEFAULT 1,
  updated_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS collab_members (
  playlist_id TEXT NOT NULL,
  user_id TEXT NOT NULL,
  username TEXT NOT NULL,
  role TEXT NOT NULL,
  joined_at INTEGER NOT NULL,
  PRIMARY KEY (playlist_id, user_id),
  FOREIGN KEY (playlist_id) REFERENCES collab_playlists(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_collab_members_user ON collab_members(user_id);

CREATE TABLE IF NOT EXISTS collab_tracks (
  playlist_id TEXT NOT NULL,
  track_key TEXT NOT NULL,
  track_json TEXT NOT NULL,
  added_by_user_id TEXT NOT NULL,
  added_by_name TEXT NOT NULL,
  added_at INTEGER NOT NULL,
  is_deleted INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (playlist_id, track_key),
  FOREIGN KEY (playlist_id) REFERENCES collab_playlists(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS friend_blends (
  id TEXT PRIMARY KEY,
  invite_code TEXT UNIQUE NOT NULL,
  user_a_id TEXT NOT NULL,
  user_a_name TEXT NOT NULL,
  user_b_id TEXT NOT NULL DEFAULT '',
  user_b_name TEXT NOT NULL DEFAULT '',
  match_percent INTEGER NOT NULL DEFAULT 0,
  shared_vibe_label TEXT NOT NULL DEFAULT '',
  tracks_json TEXT NOT NULL DEFAULT '[]',
  refreshed_at INTEGER NOT NULL DEFAULT 0,
  refresh_date TEXT NOT NULL DEFAULT '',
  refresh_count_today INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_friend_blends_user_a ON friend_blends(user_a_id);
CREATE INDEX IF NOT EXISTS idx_friend_blends_user_b ON friend_blends(user_b_id);
