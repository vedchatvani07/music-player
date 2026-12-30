use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use rusqlite::{params, Connection, Result};
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct LocalPlaylist {
    pub id: String,
    pub name: String,
    pub description: Option<String>,
    pub cover_image: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct LocalPlaylistTrack {
    pub playlist_id: String,
    pub track_id: String,
    pub track_json: String,
    pub position: i32,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct LocalFavorite {
    pub track_id: String,
    pub track_json: String,
    pub added_at: i64,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct LocalHistoryItem {
    pub id: i64,
    pub track_id: String,
    pub track_json: String,
    pub played_at: i64,
}

// ── Multi-Device Conflict-Free Delta Sync Models ──────────────────────────────

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct SyncPlaylist {
    pub id: String,
    pub name: String,
    pub description: Option<String>,
    pub cover_image: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
    pub is_deleted: i32,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct SyncPlaylistTrack {
    pub playlist_id: String,
    pub track_id: String,
    pub track_json: String,
    pub position: i32,
    pub updated_at: i64,
    pub is_deleted: i32,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct SyncFavorite {
    pub track_id: String,
    pub track_json: String,
    pub added_at: i64,
    pub updated_at: i64,
    pub is_deleted: i32,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct SyncHistoryItem {
    pub track_id: String,
    pub track_json: String,
    pub played_at: i64,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct SyncSetting {
    pub key: String,
    pub value: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct SyncPayload {
    pub client_id: Option<String>,
    pub client_timestamp: i64,
    pub playlists: Vec<SyncPlaylist>,
    pub playlist_tracks: Vec<SyncPlaylistTrack>,
    pub favorites: Vec<SyncFavorite>,
    pub history: Vec<SyncHistoryItem>,
    pub settings: Vec<SyncSetting>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct MergeStats {
    pub playlists_merged: usize,
    pub tracks_merged: usize,
    pub favorites_merged: usize,
    pub history_merged: usize,
}

pub struct DbState {
    pub conn: Mutex<Connection>,
    pub db_path: PathBuf,
}

impl DbState {
    pub fn open(path: &Path) -> Result<Self> {
        let conn = Connection::open(path)?;

        // Performance pragmas: WAL mode & normal synchronous for instant SSD writes
        let _ = conn.query_row("PRAGMA journal_mode=WAL", [], |r| r.get::<_, String>(0));
        let _ = conn.pragma_update(None, "synchronous", "NORMAL");

        conn.execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS settings (
                key   TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS playlists (
                id          TEXT PRIMARY KEY,
                name        TEXT NOT NULL,
                description TEXT,
                cover_image TEXT,
                created_at  INTEGER NOT NULL,
                updated_at  INTEGER NOT NULL,
                is_deleted  INTEGER DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS playlist_tracks (
                playlist_id TEXT NOT NULL,
                track_id    TEXT NOT NULL,
                track_json  TEXT NOT NULL,
                position    INTEGER NOT NULL,
                updated_at  INTEGER NOT NULL DEFAULT 0,
                is_deleted  INTEGER DEFAULT 0,
                PRIMARY KEY (playlist_id, track_id)
            );

            CREATE TABLE IF NOT EXISTS favorites (
                track_id    TEXT PRIMARY KEY,
                track_json  TEXT NOT NULL,
                added_at    INTEGER NOT NULL,
                updated_at  INTEGER NOT NULL DEFAULT 0,
                is_deleted  INTEGER DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS history (
                id          INTEGER PRIMARY KEY AUTOINCREMENT,
                track_id    TEXT NOT NULL,
                track_json  TEXT NOT NULL,
                played_at   INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS stream_cache (
                track_id    TEXT PRIMARY KEY,
                stream_url  TEXT NOT NULL,
                expires_at  INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS lyrics_cache (
                track_id    TEXT PRIMARY KEY,
                lyrics_json TEXT NOT NULL,
                updated_at  INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS sync_state (
                key            TEXT PRIMARY KEY,
                last_synced_at INTEGER NOT NULL,
                etag           TEXT
            );

            CREATE TABLE IF NOT EXISTS solstice_profiles (
                track_id         TEXT NOT NULL,
                model_version    TEXT NOT NULL,
                bpm              REAL NOT NULL DEFAULT 0,
                beat_confidence  REAL NOT NULL DEFAULT 0,
                duration_ms      INTEGER NOT NULL DEFAULT 0,
                profile_json     TEXT NOT NULL,
                updated_at       INTEGER NOT NULL,
                PRIMARY KEY (track_id, model_version)
            );
            CREATE INDEX IF NOT EXISTS idx_solstice_profiles_updated ON solstice_profiles(updated_at DESC);

            CREATE INDEX IF NOT EXISTS idx_history_played_at ON history(played_at DESC);
            CREATE INDEX IF NOT EXISTS idx_history_track_id ON history(track_id);
            CREATE INDEX IF NOT EXISTS idx_playlist_tracks_pos ON playlist_tracks(playlist_id, position);
            CREATE INDEX IF NOT EXISTS idx_favorites_added ON favorites(added_at DESC);
            "#,
        )?;

        // Non-destructive migrations for existing databases to support row-level timestamp & soft-delete conflict resolution
        let _ = conn.execute("ALTER TABLE playlists ADD COLUMN is_deleted INTEGER DEFAULT 0", []);
        let _ = conn.execute("ALTER TABLE playlist_tracks ADD COLUMN updated_at INTEGER DEFAULT 0", []);
        let _ = conn.execute("ALTER TABLE playlist_tracks ADD COLUMN is_deleted INTEGER DEFAULT 0", []);
        let _ = conn.execute("ALTER TABLE favorites ADD COLUMN updated_at INTEGER DEFAULT 0", []);
        let _ = conn.execute("ALTER TABLE favorites ADD COLUMN is_deleted INTEGER DEFAULT 0", []);

        // Backfill timestamps for pre-existing records if needed
        let _ = conn.execute("UPDATE playlists SET is_deleted = 0 WHERE is_deleted IS NULL", []);
        let _ = conn.execute("UPDATE playlist_tracks SET updated_at = (SELECT updated_at FROM playlists WHERE playlists.id = playlist_tracks.playlist_id) WHERE updated_at = 0 OR updated_at IS NULL", []);
        let _ = conn.execute("UPDATE playlist_tracks SET is_deleted = 0 WHERE is_deleted IS NULL", []);
        let _ = conn.execute("UPDATE favorites SET updated_at = added_at WHERE updated_at = 0 OR updated_at IS NULL", []);
        let _ = conn.execute("UPDATE favorites SET is_deleted = 0 WHERE is_deleted IS NULL", []);

        // Self-healing migration: Backfill albumArt for any playlist tracks missing cover art
        if let Ok(mut stmt) = conn.prepare("SELECT playlist_id, track_id, track_json FROM playlist_tracks WHERE track_json NOT LIKE '%albumArt%'") {
            let rows: Vec<(String, String, String)> = stmt.query_map([], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?))
            }).map(|it| it.filter_map(|r| r.ok()).collect()).unwrap_or_default();

            for (pl_id, tr_id, tr_json) in rows {
                if let Ok(mut val) = serde_json::from_str::<serde_json::Value>(&tr_json) {
                    let tid = val.get("providerTrackId")
                        .or_else(|| val.get("id"))
                        .and_then(|v| v.as_str())
                        .map(|s| s.to_string())
                        .unwrap_or(tr_id.clone());

                    if tid.len() == 11 {
                        val["albumArt"] = serde_json::Value::String(format!("https://i.ytimg.com/vi/{}/hqdefault.jpg", tid));
                        if val.get("provider").is_none() {
                            val["provider"] = serde_json::Value::String("youtube".to_string());
                        }
                        if val.get("providerTrackId").is_none() {
                            val["providerTrackId"] = serde_json::Value::String(tid.clone());
                        }
                        let _ = conn.execute(
                            "UPDATE playlist_tracks SET track_json = ?1 WHERE playlist_id = ?2 AND track_id = ?3",
                            params![serde_json::to_string(&val).unwrap_or(tr_json), pl_id, tr_id],
                        );
                    }
                }
            }
        }

        // Backfill playlists cover_image if empty using first track
        let _ = conn.execute(
            r#"
            UPDATE playlists
            SET cover_image = (
                SELECT json_extract(track_json, '$.albumArt')
                FROM playlist_tracks
                WHERE playlist_tracks.playlist_id = playlists.id
                  AND playlist_tracks.is_deleted = 0
                  AND json_extract(track_json, '$.albumArt') IS NOT NULL
                ORDER BY position ASC
                LIMIT 1
            )
            WHERE cover_image IS NULL OR cover_image = ''
            "#,
            [],
        );

        Ok(Self {
            conn: Mutex::new(conn),
            db_path: path.to_path_buf(),
        })
    }
}

// ── Database Operations & Tauri Commands ─────────────────────────────────────

#[tauri::command]
pub async fn db_get_setting(state: tauri::State<'_, DbState>, key: String) -> Result<Option<String>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let mut stmt = conn.prepare("SELECT value FROM settings WHERE key = ?1").map_err(|e| e.to_string())?;
    let res = stmt.query_row(params![key], |r| r.get(0));
    match res {
        Ok(val) => Ok(Some(val)),
        Err(rusqlite::Error::QueryReturnedNoRows) => Ok(None),
        Err(e) => Err(e.to_string()),
    }
}

#[tauri::command]
pub async fn db_set_setting(state: tauri::State<'_, DbState>, key: String, value: String) -> Result<(), String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    conn.execute(
        "INSERT INTO settings (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = ?2",
        params![key, value],
    ).map_err(|e| e.to_string())?;
    Ok(())
}

#[tauri::command]
pub async fn db_save_playlist(
    state: tauri::State<'_, DbState>,
    id: String,
    name: String,
    description: Option<String>,
    cover_image: Option<String>,
) -> Result<LocalPlaylist, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    conn.execute(
        r#"
        INSERT INTO playlists (id, name, description, cover_image, created_at, updated_at, is_deleted)
        VALUES (?1, ?2, ?3, ?4, ?5, ?5, 0)
        ON CONFLICT(id) DO UPDATE SET
            name = ?2,
            description = ?3,
            cover_image = ?4,
            updated_at = ?5,
            is_deleted = 0
        "#,
        params![id, name, description, cover_image, now],
    ).map_err(|e| e.to_string())?;

    Ok(LocalPlaylist {
        id,
        name,
        description,
        cover_image,
        created_at: now,
        updated_at: now,
    })
}

#[tauri::command]
pub async fn update_playlist_name(
    state: tauri::State<'_, DbState>,
    playlist_id: String,
    new_name: String,
) -> Result<bool, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    conn.execute(
        "UPDATE playlists SET name = ?1, updated_at = ?2 WHERE id = ?3",
        params![new_name, now, playlist_id],
    ).map_err(|e| e.to_string())?;
    Ok(true)
}

#[tauri::command]
pub async fn db_get_playlists(state: tauri::State<'_, DbState>) -> Result<Vec<LocalPlaylist>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let mut stmt = conn
        .prepare("SELECT id, name, description, cover_image, created_at, updated_at FROM playlists WHERE is_deleted = 0 ORDER BY updated_at DESC")
        .map_err(|e| e.to_string())?;

    let rows = stmt
        .query_map([], |r| {
            Ok(LocalPlaylist {
                id: r.get(0)?,
                name: r.get(1)?,
                description: r.get(2)?,
                cover_image: r.get(3)?,
                created_at: r.get(4)?,
                updated_at: r.get(5)?,
            })
        })
        .map_err(|e| e.to_string())?;

    let mut list = Vec::new();
    for item in rows {
        list.push(item.map_err(|e| e.to_string())?);
    }
    Ok(list)
}

#[tauri::command]
pub async fn db_delete_playlist(state: tauri::State<'_, DbState>, id: String) -> Result<bool, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    // Soft delete playlist and associated tracks so tombstone propagates during cloud sync
    conn.execute(
        "UPDATE playlist_tracks SET is_deleted = 1, updated_at = ?1 WHERE playlist_id = ?2",
        params![now, id],
    ).map_err(|e| e.to_string())?;

    let count = conn.execute(
        "UPDATE playlists SET is_deleted = 1, updated_at = ?1 WHERE id = ?2",
        params![now, id],
    ).map_err(|e| e.to_string())?;

    Ok(count > 0)
}

#[tauri::command]
pub async fn db_add_track_to_playlist(
    state: tauri::State<'_, DbState>,
    playlist_id: String,
    track_id: String,
    track_json: String,
) -> Result<(), String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let max_pos: i32 = conn
        .query_row(
            "SELECT COALESCE(MAX(position), -1) FROM playlist_tracks WHERE playlist_id = ?1 AND is_deleted = 0",
            params![playlist_id],
            |r| r.get(0),
        )
        .unwrap_or(-1);

    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    conn.execute(
        r#"
        INSERT INTO playlist_tracks (playlist_id, track_id, track_json, position, updated_at, is_deleted)
        VALUES (?1, ?2, ?3, ?4, ?5, 0)
        ON CONFLICT(playlist_id, track_id) DO UPDATE SET track_json = ?3, position = ?4, updated_at = ?5, is_deleted = 0
        "#,
        params![playlist_id, track_id, track_json, max_pos + 1, now],
    ).map_err(|e| e.to_string())?;

    // If playlist does not have a cover image, check if track_json has albumArt
    if let Ok(val) = serde_json::from_str::<serde_json::Value>(&track_json) {
        if let Some(art) = val.get("albumArt").and_then(|a| a.as_str()) {
            if !art.is_empty() {
                let _ = conn.execute(
                    "UPDATE playlists SET updated_at = ?1, cover_image = CASE WHEN cover_image IS NULL OR cover_image = '' THEN ?2 ELSE cover_image END WHERE id = ?3",
                    params![now, art, playlist_id],
                );
                return Ok(());
            }
        }
    }

    let _ = conn.execute(
        "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
        params![now, playlist_id],
    );

    Ok(())
}

#[tauri::command]
pub async fn db_remove_track_from_playlist(
    state: tauri::State<'_, DbState>,
    playlist_id: String,
    track_id: String,
) -> Result<bool, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    let count = conn.execute(
        "UPDATE playlist_tracks SET is_deleted = 1, updated_at = ?1 WHERE playlist_id = ?2 AND track_id = ?3",
        params![now, playlist_id, track_id],
    ).map_err(|e| e.to_string())?;

    let _ = conn.execute(
        "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
        params![now, playlist_id],
    );

    Ok(count > 0)
}

#[tauri::command]
pub async fn db_set_playlist_tracks(
    state: tauri::State<'_, DbState>,
    playlist_id: String,
    tracks: Vec<String>,
) -> Result<(), String> {
    let mut conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    let tx = conn.transaction().map_err(|e| e.to_string())?;

    // Mark previous playlist tracks as deleted first
    tx.execute(
        "UPDATE playlist_tracks SET is_deleted = 1, updated_at = ?1 WHERE playlist_id = ?2",
        params![now, playlist_id],
    ).map_err(|e| e.to_string())?;

    for (pos, track_json) in tracks.iter().enumerate() {
        let track_id = if let Ok(val) = serde_json::from_str::<serde_json::Value>(track_json) {
            val.get("providerTrackId")
                .or_else(|| val.get("id"))
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string()
        } else {
            format!("track_{}", pos)
        };

        tx.execute(
            r#"
            INSERT INTO playlist_tracks (playlist_id, track_id, track_json, position, updated_at, is_deleted)
            VALUES (?1, ?2, ?3, ?4, ?5, 0)
            ON CONFLICT(playlist_id, track_id) DO UPDATE SET track_json = ?3, position = ?4, updated_at = ?5, is_deleted = 0
            "#,
            params![playlist_id, track_id, track_json, pos as i32, now],
        ).map_err(|e| e.to_string())?;
    }

    let first_art: Option<String> = tracks.first().and_then(|t_json| {
        serde_json::from_str::<serde_json::Value>(t_json).ok().and_then(|val| {
            val.get("albumArt").and_then(|a| a.as_str()).map(|s| s.to_string())
        })
    });

    if let Some(art) = first_art {
        let _ = tx.execute(
            "UPDATE playlists SET updated_at = ?1, cover_image = ?2 WHERE id = ?3",
            params![now, art, playlist_id],
        );
    } else {
        let _ = tx.execute(
            "UPDATE playlists SET updated_at = ?1 WHERE id = ?2",
            params![now, playlist_id],
        );
    }

    tx.commit().map_err(|e| e.to_string())?;
    Ok(())
}

#[tauri::command]
pub async fn db_get_playlist_tracks(state: tauri::State<'_, DbState>, playlist_id: String) -> Result<Vec<String>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let mut stmt = conn
        .prepare("SELECT track_json FROM playlist_tracks WHERE playlist_id = ?1 AND is_deleted = 0 ORDER BY position ASC")
        .map_err(|e| e.to_string())?;

    let rows = stmt.query_map(params![playlist_id], |r| r.get::<_, String>(0)).map_err(|e| e.to_string())?;
    let mut list = Vec::new();
    for track_str in rows {
        list.push(track_str.map_err(|e| e.to_string())?);
    }
    Ok(list)
}

#[tauri::command]
pub async fn db_toggle_favorite(
    state: tauri::State<'_, DbState>,
    track_id: String,
    track_json: String,
) -> Result<bool, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    let is_fav: Option<i32> = conn
        .query_row(
            "SELECT is_deleted FROM favorites WHERE track_id = ?1",
            params![track_id],
            |r| r.get(0),
        )
        .ok();

    match is_fav {
        Some(0) => {
            // Already active favorite: soft-delete to mark as unliked
            conn.execute(
                "UPDATE favorites SET is_deleted = 1, updated_at = ?1 WHERE track_id = ?2",
                params![now, track_id],
            ).map_err(|e| e.to_string())?;
            Ok(false)
        }
        Some(_) => {
            // Previously unliked/soft-deleted: reactivate with current timestamp
            conn.execute(
                "UPDATE favorites SET is_deleted = 0, track_json = ?1, updated_at = ?2 WHERE track_id = ?3",
                params![track_json, now, track_id],
            ).map_err(|e| e.to_string())?;
            Ok(true)
        }
        None => {
            // Brand new favorite
            conn.execute(
                "INSERT INTO favorites (track_id, track_json, added_at, updated_at, is_deleted) VALUES (?1, ?2, ?3, ?3, 0)",
                params![track_id, track_json, now],
            ).map_err(|e| e.to_string())?;
            Ok(true)
        }
    }
}

#[tauri::command]
pub async fn db_get_favorites(state: tauri::State<'_, DbState>) -> Result<Vec<String>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let mut stmt = conn
        .prepare("SELECT track_json FROM favorites WHERE is_deleted = 0 ORDER BY updated_at DESC")
        .map_err(|e| e.to_string())?;

    let rows = stmt.query_map([], |r| r.get::<_, String>(0)).map_err(|e| e.to_string())?;
    let mut list = Vec::new();
    for track_str in rows {
        list.push(track_str.map_err(|e| e.to_string())?);
    }
    Ok(list)
}

#[tauri::command]
pub async fn db_add_history(state: tauri::State<'_, DbState>, track_id: String, track_json: String) -> Result<(), String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    // Keep history additive for play stats, while maintaining fast queries
    conn.execute(
        "INSERT INTO history (track_id, track_json, played_at) VALUES (?1, ?2, ?3)",
        params![track_id, track_json, now],
    ).map_err(|e| e.to_string())?;

    // Prune excessive ancient history (> 10,000 items) only when count exceeds threshold to avoid unindexed scans on every play
    let count: i64 = conn.query_row("SELECT COUNT(*) FROM history", [], |r| r.get(0)).unwrap_or(0);
    if count > 10500 {
        let _ = conn.execute(
            "DELETE FROM history WHERE id NOT IN (SELECT id FROM history ORDER BY played_at DESC LIMIT 10000)",
            [],
        );
    }

    Ok(())
}

#[tauri::command]
pub async fn db_get_history(state: tauri::State<'_, DbState>, limit: Option<i32>) -> Result<Vec<String>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let max = limit.unwrap_or(50);
    let mut stmt = conn
        .prepare(
            r#"
            SELECT track_json, COUNT(*) as play_count, MAX(played_at) as last_played
            FROM history
            GROUP BY track_id
            ORDER BY MAX(played_at) DESC
            LIMIT ?1
            "#,
        )
        .map_err(|e| e.to_string())?;

    let rows = stmt.query_map(params![max], |r| {
        let json_str: String = r.get(0)?;
        let play_count: i64 = r.get(1)?;
        let last_played: i64 = r.get(2)?;
        Ok((json_str, play_count, last_played))
    }).map_err(|e| e.to_string())?;

    let mut list = Vec::new();
    for row in rows {
        let (json_str, play_count, last_played) = row.map_err(|e| e.to_string())?;
        if let Ok(mut val) = serde_json::from_str::<serde_json::Value>(&json_str) {
            if let Some(obj) = val.as_object_mut() {
                obj.insert("playCount".to_string(), serde_json::json!(play_count));
                obj.insert("playedAt".to_string(), serde_json::json!(last_played));
                let dur = obj.get("duration").and_then(|d| d.as_f64()).unwrap_or(180.0);
                let total_sec = (play_count as f64) * dur;
                obj.insert("totalSecondsStreamed".to_string(), serde_json::json!(total_sec));
                obj.insert("minutesStreamed".to_string(), serde_json::json!((total_sec / 60.0).round().max(1.0) as i64));
            }
            if let Ok(updated_str) = serde_json::to_string(&val) {
                list.push(updated_str);
                continue;
            }
        }
        list.push(json_str);
    }
    Ok(list)
}

/// Smart Dynamic Playlist: Top 25 most played tracks from the past 30 days
#[tauri::command]
pub async fn db_get_most_played_month(state: tauri::State<'_, DbState>, limit: Option<i32>) -> Result<Vec<String>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let max = limit.unwrap_or(25);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    // 30 days cutoff in milliseconds
    let cutoff = now.saturating_sub(30 * 24 * 60 * 60 * 1000);

    let mut stmt = conn
        .prepare(
            r#"
            SELECT track_json, COUNT(*) as play_count, MAX(played_at) as last_played
            FROM history
            WHERE played_at >= ?1
            GROUP BY track_id
            ORDER BY COUNT(*) DESC, MAX(played_at) DESC
            LIMIT ?2
            "#,
        )
        .map_err(|e| e.to_string())?;

    let rows = stmt.query_map(params![cutoff, max], |r| {
        let json_str: String = r.get(0)?;
        let play_count: i64 = r.get(1)?;
        let last_played: i64 = r.get(2)?;
        Ok((json_str, play_count, last_played))
    }).map_err(|e| e.to_string())?;

    let mut list = Vec::new();
    for row in rows {
        let (json_str, play_count, last_played) = row.map_err(|e| e.to_string())?;
        if let Ok(mut val) = serde_json::from_str::<serde_json::Value>(&json_str) {
            if let Some(obj) = val.as_object_mut() {
                obj.insert("playCount".to_string(), serde_json::json!(play_count));
                obj.insert("playedAt".to_string(), serde_json::json!(last_played));
                let dur = obj.get("duration").and_then(|d| d.as_f64()).unwrap_or(180.0);
                let total_sec = (play_count as f64) * dur;
                obj.insert("totalSecondsStreamed".to_string(), serde_json::json!(total_sec));
                obj.insert("minutesStreamed".to_string(), serde_json::json!((total_sec / 60.0).round().max(1.0) as i64));
            }
            if let Ok(updated_str) = serde_json::to_string(&val) {
                list.push(updated_str);
                continue;
            }
        }
        list.push(json_str);
    }
    Ok(list)
}

/// Smart Dynamic Playlist: Songs in Liked/Favorites not played in > 3 weeks (21 days)
#[tauri::command]
pub async fn db_get_forgotten_favorites(state: tauri::State<'_, DbState>, limit: Option<i32>) -> Result<Vec<String>, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let max = limit.unwrap_or(50);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    // 21 days cutoff in milliseconds
    let cutoff = now.saturating_sub(21 * 24 * 60 * 60 * 1000);

    let mut stmt = conn
        .prepare(
            r#"
            SELECT f.track_json
            FROM favorites f
            LEFT JOIN (
                SELECT track_id, MAX(played_at) as last_played
                FROM history
                GROUP BY track_id
            ) h ON f.track_id = h.track_id
            WHERE f.is_deleted = 0
              AND (h.last_played IS NULL OR h.last_played < ?1)
            ORDER BY COALESCE(h.last_played, f.added_at) ASC
            LIMIT ?2
            "#,
        )
        .map_err(|e| e.to_string())?;

    let rows = stmt.query_map(params![cutoff, max], |r| r.get::<_, String>(0)).map_err(|e| e.to_string())?;
    let mut list = Vec::new();
    for track_str in rows {
        list.push(track_str.map_err(|e| e.to_string())?);
    }
    Ok(list)
}

// ── Multi-Device Conflict-Free Delta Export & Merge Commands ─────────────────

/// Exports local changes (or full database state if since_timestamp == 0) for cloud sync
#[tauri::command]
pub async fn db_export_sync_data(
    state: tauri::State<'_, DbState>,
    since_timestamp: Option<i64>,
) -> Result<SyncPayload, String> {
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let since = since_timestamp.unwrap_or(0);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);

    // 1. Playlists (including soft-deleted tombstones)
    let mut p_stmt = conn
        .prepare("SELECT id, name, description, cover_image, created_at, updated_at, is_deleted FROM playlists WHERE updated_at >= ?1")
        .map_err(|e| e.to_string())?;
    let playlists = p_stmt
        .query_map(params![since], |r| {
            Ok(SyncPlaylist {
                id: r.get(0)?,
                name: r.get(1)?,
                description: r.get(2)?,
                cover_image: r.get(3)?,
                created_at: r.get(4)?,
                updated_at: r.get(5)?,
                is_deleted: r.get(6)?,
            })
        })
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .collect();

    // 2. Playlist Tracks (including soft-deleted tombstones)
    let mut pt_stmt = conn
        .prepare("SELECT playlist_id, track_id, track_json, position, updated_at, is_deleted FROM playlist_tracks WHERE updated_at >= ?1")
        .map_err(|e| e.to_string())?;
    let playlist_tracks = pt_stmt
        .query_map(params![since], |r| {
            Ok(SyncPlaylistTrack {
                playlist_id: r.get(0)?,
                track_id: r.get(1)?,
                track_json: r.get(2)?,
                position: r.get(3)?,
                updated_at: r.get(4)?,
                is_deleted: r.get(5)?,
            })
        })
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .collect();

    // 3. Favorites (including soft-deleted tombstones)
    let mut f_stmt = conn
        .prepare("SELECT track_id, track_json, added_at, updated_at, is_deleted FROM favorites WHERE updated_at >= ?1")
        .map_err(|e| e.to_string())?;
    let favorites = f_stmt
        .query_map(params![since], |r| {
            Ok(SyncFavorite {
                track_id: r.get(0)?,
                track_json: r.get(1)?,
                added_at: r.get(2)?,
                updated_at: r.get(3)?,
                is_deleted: r.get(4)?,
            })
        })
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .collect();

    // 4. Listening History (Additive union - sync recent 500 plays)
    let mut h_stmt = conn
        .prepare("SELECT track_id, track_json, played_at FROM history WHERE played_at >= ?1 ORDER BY played_at DESC LIMIT 500")
        .map_err(|e| e.to_string())?;
    let history = h_stmt
        .query_map(params![since], |r| {
            Ok(SyncHistoryItem {
                track_id: r.get(0)?,
                track_json: r.get(1)?,
                played_at: r.get(2)?,
            })
        })
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .collect();

    // 5. Settings
    let mut s_stmt = conn
        .prepare("SELECT key, value FROM settings WHERE key IN ('melo_username', 'close_to_tray')")
        .map_err(|e| e.to_string())?;
    let settings = s_stmt
        .query_map([], |r| {
            Ok(SyncSetting {
                key: r.get(0)?,
                value: r.get(1)?,
            })
        })
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .collect();

    Ok(SyncPayload {
        client_id: None,
        client_timestamp: now,
        playlists,
        playlist_tracks,
        favorites,
        history,
        settings,
    })
}

/// Atomically merges remote changes into local database using row-level timestamps (Last-Write-Wins)
#[tauri::command]
pub async fn db_merge_sync_data(
    state: tauri::State<'_, DbState>,
    payload: SyncPayload,
) -> Result<MergeStats, String> {
    let mut conn = state.conn.lock().map_err(|e| e.to_string())?;
    let tx = conn.transaction().map_err(|e| e.to_string())?;

    let mut playlists_merged = 0;
    let mut tracks_merged = 0;
    let mut favorites_merged = 0;
    let mut history_merged = 0;

    // 1. Merge Playlists (Row-level LWW by updated_at)
    for p in &payload.playlists {
        let local_info: Option<(i64, i32)> = tx
            .query_row(
                "SELECT updated_at, is_deleted FROM playlists WHERE id = ?1",
                params![&p.id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .ok();

        match local_info {
            Some((local_updated_at, _)) => {
                if p.updated_at > local_updated_at {
                    tx.execute(
                        r#"
                        UPDATE playlists SET
                            name = ?1,
                            description = ?2,
                            cover_image = ?3,
                            updated_at = ?4,
                            is_deleted = ?5
                        WHERE id = ?6
                        "#,
                        params![&p.name, &p.description, &p.cover_image, p.updated_at, p.is_deleted, &p.id],
                    ).map_err(|e| e.to_string())?;
                    playlists_merged += 1;
                }
            }
            None => {
                tx.execute(
                    r#"
                    INSERT INTO playlists (id, name, description, cover_image, created_at, updated_at, is_deleted)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                    "#,
                    params![&p.id, &p.name, &p.description, &p.cover_image, p.created_at, p.updated_at, p.is_deleted],
                ).map_err(|e| e.to_string())?;
                playlists_merged += 1;
            }
        }
    }

    // 2. Merge Playlist Tracks (Row-level LWW by updated_at)
    for pt in &payload.playlist_tracks {
        let local_info: Option<i64> = tx
            .query_row(
                "SELECT updated_at FROM playlist_tracks WHERE playlist_id = ?1 AND track_id = ?2",
                params![&pt.playlist_id, &pt.track_id],
                |r| r.get(0),
            )
            .ok();

        match local_info {
            Some(local_updated_at) => {
                if pt.updated_at > local_updated_at {
                    tx.execute(
                        r#"
                        UPDATE playlist_tracks SET
                            track_json = ?1,
                            position = ?2,
                            updated_at = ?3,
                            is_deleted = ?4
                        WHERE playlist_id = ?5 AND track_id = ?6
                        "#,
                        params![&pt.track_json, pt.position, pt.updated_at, pt.is_deleted, &pt.playlist_id, &pt.track_id],
                    ).map_err(|e| e.to_string())?;
                    tracks_merged += 1;
                }
            }
            None => {
                tx.execute(
                    r#"
                    INSERT INTO playlist_tracks (playlist_id, track_id, track_json, position, updated_at, is_deleted)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                    "#,
                    params![&pt.playlist_id, &pt.track_id, &pt.track_json, pt.position, pt.updated_at, pt.is_deleted],
                ).map_err(|e| e.to_string())?;
                tracks_merged += 1;
            }
        }
    }

    // 3. Merge Favorites (Row-level LWW by updated_at)
    for f in &payload.favorites {
        let local_info: Option<i64> = tx
            .query_row(
                "SELECT updated_at FROM favorites WHERE track_id = ?1",
                params![&f.track_id],
                |r| r.get(0),
            )
            .ok();

        match local_info {
            Some(local_updated_at) => {
                if f.updated_at > local_updated_at {
                    tx.execute(
                        r#"
                        UPDATE favorites SET
                            track_json = ?1,
                            updated_at = ?2,
                            is_deleted = ?3
                        WHERE track_id = ?4
                        "#,
                        params![&f.track_json, f.updated_at, f.is_deleted, &f.track_id],
                    ).map_err(|e| e.to_string())?;
                    favorites_merged += 1;
                }
            }
            None => {
                tx.execute(
                    r#"
                    INSERT INTO favorites (track_id, track_json, added_at, updated_at, is_deleted)
                    VALUES (?1, ?2, ?3, ?4, ?5)
                    "#,
                    params![&f.track_id, &f.track_json, f.added_at, f.updated_at, f.is_deleted],
                ).map_err(|e| e.to_string())?;
                favorites_merged += 1;
            }
        }
    }

    // 4. Merge History (Pure Additive Union: insert if not already logged at identical timestamp)
    for h in &payload.history {
        let exists: bool = tx
            .query_row(
                "SELECT 1 FROM history WHERE track_id = ?1 AND played_at = ?2",
                params![&h.track_id, h.played_at],
                |_| Ok(true),
            )
            .unwrap_or(false);

        if !exists {
            tx.execute(
                "INSERT INTO history (track_id, track_json, played_at) VALUES (?1, ?2, ?3)",
                params![&h.track_id, &h.track_json, h.played_at],
            ).map_err(|e| e.to_string())?;
            history_merged += 1;
        }
    }

    // 5. Merge Settings (Username fallback)
    for s in &payload.settings {
        if s.key == "melo_username" {
            let local_username: Option<String> = tx
                .query_row(
                    "SELECT value FROM settings WHERE key = 'melo_username'",
                    [],
                    |r| r.get(0),
                )
                .ok();
            if local_username.is_none() || local_username.as_deref() == Some("listener") {
                let _ = tx.execute(
                    "INSERT INTO settings (key, value) VALUES ('melo_username', ?1) ON CONFLICT(key) DO UPDATE SET value = ?1",
                    params![&s.value],
                );
            }
        }
    }

    // Record last sync timestamp
    let _ = tx.execute(
        "INSERT INTO sync_state (key, last_synced_at) VALUES ('gdrive_delta', ?1) ON CONFLICT(key) DO UPDATE SET last_synced_at = ?1",
        params![payload.client_timestamp],
    );

    tx.commit().map_err(|e| e.to_string())?;

    Ok(MergeStats {
        playlists_merged,
        tracks_merged,
        favorites_merged,
        history_merged,
    })
}

// ── Google Drive Sync (Bring Your Own Cloud) File Operations ─────────────────

/// Reads the local database.sqlite binary for uploading to Google Drive AppData
#[tauri::command]
pub async fn db_export_sqlite(state: tauri::State<'_, DbState>) -> Result<Vec<u8>, String> {
    // Flush WAL checkpoints to main db file before snapshotting
    let conn = state.conn.lock().map_err(|e| e.to_string())?;
    let _ = conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
    drop(conn);

    fs::read(&state.db_path).map_err(|e| format!("Failed to read database.sqlite: {}", e))
}

/// Restores the local database.sqlite from Google Drive backup
#[tauri::command]
pub async fn db_import_sqlite(state: tauri::State<'_, DbState>, data: Vec<u8>) -> Result<bool, String> {
    if data.is_empty() {
        return Err("Cannot import empty database".to_string());
    }

    let mut conn = state.conn.lock().map_err(|e| e.to_string())?;
    // Close existing connection by replacing with in-memory placeholder
    *conn = Connection::open_in_memory().map_err(|e| e.to_string())?;

    // Write downloaded cloud bytes to database.sqlite
    fs::write(&state.db_path, data).map_err(|e| format!("Failed to write database.sqlite: {}", e))?;

    // Reopen updated database file
    let new_conn = Connection::open(&state.db_path).map_err(|e| e.to_string())?;
    let _ = new_conn.pragma_update(None, "synchronous", "NORMAL");
    *conn = new_conn;

    println!("[SQLITE] database.sqlite successfully restored from Google Drive backup!");
    Ok(true)
}
