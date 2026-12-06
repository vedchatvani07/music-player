use std::collections::HashSet;
use std::time::Duration;
use serde::{Deserialize, Serialize};
use serde_json::Value;

const REQUEST_TIMEOUT: Duration = Duration::from_millis(3500);
const DEEZER_API_BASE: &str = "https://api.deezer.com";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CleanCandidateTrack {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration: u64,
    pub thumbnail: String,
    #[serde(default)]
    pub bpm: Option<f32>,
    #[serde(default)]
    pub rank: Option<u64>,
    #[serde(default)]
    pub genres: Vec<String>,
    #[serde(default)]
    pub source: String,
}

async fn fetch_json(url: &str, query: Option<&[(&str, &str)]>) -> Option<Value> {
    let client = crate::flac_download::shared_download_client();
    let mut req = client
        .get(url)
        .header("User-Agent", "MELO-Desktop/0.1.0")
        .timeout(REQUEST_TIMEOUT);

    if let Some(params) = query {
        req = req.query(params);
    }

    let resp = req.send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }

    resp.json::<Value>().await.ok()
}

fn extract_genres_from_value(item: &Value) -> Vec<String> {
    let mut out = Vec::new();
    let genre_arr = item
        .get("genres")
        .and_then(|g| g.get("data"))
        .and_then(|v| v.as_array())
        .or_else(|| {
            item.get("album")
                .and_then(|a| a.get("genres"))
                .and_then(|g| g.get("data"))
                .and_then(|v| v.as_array())
        });

    if let Some(arr) = genre_arr {
        for g in arr {
            if let Some(name) = g.get("name").and_then(|v| v.as_str()) {
                let clean = name.trim();
                if !clean.is_empty() && !out.iter().any(|x: &String| x.eq_ignore_ascii_case(clean))
                {
                    out.push(clean.to_string());
                }
            }
        }
    }
    out
}

fn parse_deezer_track_with_source(item: &Value, source: &str) -> Option<CleanCandidateTrack> {
    let item_type = item.get("type").and_then(|v| v.as_str()).unwrap_or("track");
    if item_type != "track" {
        return None;
    }

    let title = item
        .get("title_short")
        .or_else(|| item.get("title"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())?
        .to_string();

    let artist = item
        .get("artist")
        .and_then(|a| a.get("name"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())?
        .to_string();

    let duration = item.get("duration").and_then(|v| v.as_u64()).unwrap_or(0);
    if duration < 60 {
        return None;
    }

    let album = item
        .get("album")
        .and_then(|a| a.get("title"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .unwrap_or("")
        .to_string();

    let thumbnail = item
        .get("album")
        .and_then(|a| {
            a.get("cover_xl")
                .or_else(|| a.get("cover_big"))
                .or_else(|| a.get("cover_medium"))
                .or_else(|| a.get("cover"))
        })
        .or_else(|| {
            item.get("artist").and_then(|a| {
                a.get("picture_xl")
                    .or_else(|| a.get("picture_big"))
                    .or_else(|| a.get("picture_medium"))
            })
        })
        .and_then(|v| v.as_str())
        .map(str::trim)
        .unwrap_or("")
        .to_string();

    let bpm = item
        .get("bpm")
        .and_then(|v| v.as_f64())
        .filter(|&b| b > 0.0)
        .map(|b| b as f32);

    let rank = item.get("rank").and_then(|v| v.as_u64());
    let genres = extract_genres_from_value(item);

    Some(CleanCandidateTrack {
        title,
        artist,
        album,
        duration,
        thumbnail,
        bpm,
        rank,
        genres,
        source: source.to_string(),
    })
}

async fn fetch_artist_top_tracks(
    artist_id: u64,
    limit: usize,
    source: &str,
) -> Vec<CleanCandidateTrack> {
    let url = format!("{}/artist/{}/top", DEEZER_API_BASE, artist_id);
    let limit_str = limit.to_string();
    let Some(json) = fetch_json(&url, Some(&[("limit", limit_str.as_str())])).await else {
        return Vec::new();
    };

    json.get("data")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|item| parse_deezer_track_with_source(item, source))
                .collect()
        })
        .unwrap_or_default()
}

async fn fetch_for_seed_artist(seed_artist: String) -> Vec<CleanCandidateTrack> {
    let search_url = format!("{}/search/artist", DEEZER_API_BASE);
    let Some(search_json) =
        fetch_json(&search_url, Some(&[("q", seed_artist.as_str()), ("limit", "1")])).await
    else {
        return Vec::new();
    };

    let artist_id = search_json
        .get("data")
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first())
        .and_then(|first| first.get("id"))
        .and_then(|id| id.as_u64());

    let Some(id) = artist_id else {
        return Vec::new();
    };

    let related_url = format!("{}/artist/{}/related", DEEZER_API_BASE, id);
    let (top_tracks, related_json) = tokio::join!(
        fetch_artist_top_tracks(id, 5, "deezer_artist"),
        fetch_json(&related_url, Some(&[("limit", "4")]))
    );

    let related_ids: Vec<u64> = related_json
        .as_ref()
        .and_then(|j| j.get("data"))
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|item| item.get("id").and_then(|v| v.as_u64()))
                .take(4)
                .collect()
        })
        .unwrap_or_default();

    let mut join_set = tokio::task::JoinSet::new();
    for rel_id in related_ids {
        join_set.spawn(fetch_artist_top_tracks(rel_id, 3, "deezer_related"));
    }

    let mut tracks = top_tracks;
    while let Some(res) = join_set.join_next().await {
        if let Ok(batch) = res {
            tracks.extend(batch);
        }
    }
    tracks
}

#[tauri::command]
pub async fn fetch_clean_rec_candidates(
    seed_artists: Vec<String>,
    limit: Option<usize>,
) -> Result<Vec<CleanCandidateTrack>, String> {
    let max_items = limit.unwrap_or(40).clamp(1, 100);

    let mut unique_seeds: Vec<String> = Vec::new();
    let mut seen_seed_keys: HashSet<String> = HashSet::new();
    for raw in seed_artists {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let key = trimmed.to_lowercase();
        if seen_seed_keys.insert(key) {
            unique_seeds.push(trimmed.to_string());
            if unique_seeds.len() >= 3 {
                break;
            }
        }
    }

    if unique_seeds.is_empty() {
        return Ok(Vec::new());
    }

    let mut seed_join_set = tokio::task::JoinSet::new();
    for seed in unique_seeds {
        seed_join_set.spawn(fetch_for_seed_artist(seed));
    }

    let mut deduped: Vec<CleanCandidateTrack> = Vec::new();
    let mut seen_tracks: HashSet<String> = HashSet::new();

    while let Some(res) = seed_join_set.join_next().await {
        let Ok(batch) = res else {
            continue;
        };
        for track in batch {
            let dedupe_key = format!(
                "{}::{}",
                track.title.to_lowercase().trim(),
                track.artist.to_lowercase().trim()
            );
            if seen_tracks.insert(dedupe_key) {
                deduped.push(track);
                if deduped.len() >= max_items {
                    return Ok(deduped);
                }
            }
        }
    }

    Ok(deduped)
}

pub fn sort_similar_candidates_by_bpm_and_rank(
    candidates: &mut [CleanCandidateTrack],
    seed_bpm: Option<f32>,
) {
    let target_bpm = seed_bpm.filter(|&b| b > 0.0);
    candidates.sort_by(|a, b| {
        if let Some(sb) = target_bpm {
            let a_bpm = a.bpm.filter(|&v| v > 0.0);
            let b_bpm = b.bpm.filter(|&v| v > 0.0);
            match (a_bpm, b_bpm) {
                (Some(ab), Some(bb)) => {
                    let a_rank_bonus = (a.rank.unwrap_or(0) as f32 / 1_000_000.0).min(2.0);
                    let b_rank_bonus = (b.rank.unwrap_or(0) as f32 / 1_000_000.0).min(2.0);
                    let a_cost = (ab - sb).abs() - a_rank_bonus;
                    let b_cost = (bb - sb).abs() - b_rank_bonus;
                    return a_cost
                        .partial_cmp(&b_cost)
                        .unwrap_or(std::cmp::Ordering::Equal);
                }
                (Some(_), None) => return std::cmp::Ordering::Less,
                (None, Some(_)) => return std::cmp::Ordering::Greater,
                (None, None) => {}
            }
        }
        b.rank.unwrap_or(0).cmp(&a.rank.unwrap_or(0))
    });
}

#[tauri::command]
pub async fn fetch_similar_tracks(
    title: String,
    artist: String,
    limit: Option<usize>,
) -> Result<Vec<CleanCandidateTrack>, String> {
    let clean_title = title.trim().to_string();
    let clean_artist = artist
        .split(|c| c == ',' || c == '&')
        .next()
        .unwrap_or("")
        .trim()
        .to_string();
    let max_items = limit.unwrap_or(15).clamp(1, 25);

    if clean_title.is_empty() && clean_artist.is_empty() {
        return Ok(Vec::new());
    }

    let search_url = format!("{}/search/track", DEEZER_API_BASE);
    let structured_q = if !clean_artist.is_empty() && !clean_title.is_empty() {
        format!("artist:\"{}\" track:\"{}\"", clean_artist, clean_title)
    } else {
        format!("{} {}", clean_artist, clean_title).trim().to_string()
    };

    let mut search_json = fetch_json(&search_url, Some(&[("q", structured_q.as_str()), ("limit", "1")])).await;
    let has_hit = search_json
        .as_ref()
        .and_then(|j| j.get("data"))
        .and_then(|v| v.as_array())
        .map(|arr| !arr.is_empty())
        .unwrap_or(false);

    if !has_hit {
        let loose_q = format!("{} {}", clean_artist, clean_title).trim().to_string();
        if !loose_q.is_empty() && loose_q != structured_q {
            search_json =
                fetch_json(&search_url, Some(&[("q", loose_q.as_str()), ("limit", "1")])).await;
        }
    }

    let first_hit = search_json
        .as_ref()
        .and_then(|j| j.get("data"))
        .and_then(|v| v.as_array())
        .and_then(|arr| arr.first())
        .cloned();

    let Some(hit) = first_hit else {
        return Ok(Vec::new());
    };

    let seed_track_id = hit.get("id").and_then(|v| v.as_u64());
    let seed_artist_id = hit
        .get("artist")
        .and_then(|a| a.get("id"))
        .and_then(|v| v.as_u64());

    let Some(artist_id) = seed_artist_id else {
        return Ok(Vec::new());
    };

    let track_detail_url = seed_track_id.map(|tid| format!("{}/track/{}", DEEZER_API_BASE, tid));
    let radio_url = format!("{}/artist/{}/radio", DEEZER_API_BASE, artist_id);

    let (track_detail, radio_json) = tokio::join!(
        async {
            match track_detail_url {
                Some(ref u) => fetch_json(u, None).await,
                None => None,
            }
        },
        fetch_json(&radio_url, Some(&[("limit", "15")]))
    );

    let seed_bpm = track_detail
        .as_ref()
        .and_then(|d| d.get("bpm"))
        .and_then(|v| v.as_f64())
        .filter(|&b| b > 0.0)
        .map(|b| b as f32);

    let mut seed_genres: Vec<String> = track_detail
        .as_ref()
        .map(extract_genres_from_value)
        .unwrap_or_default();

    if seed_genres.is_empty() {
        if let Some(album_id) = track_detail
            .as_ref()
            .and_then(|d| d.get("album"))
            .and_then(|a| a.get("id"))
            .and_then(|v| v.as_u64())
        {
            let album_url = format!("{}/album/{}", DEEZER_API_BASE, album_id);
            if let Some(album_json) = fetch_json(&album_url, None).await {
                seed_genres = extract_genres_from_value(&album_json);
            }
        }
    }

    let mut raw_candidates: Vec<CleanCandidateTrack> = radio_json
        .as_ref()
        .and_then(|j| j.get("data"))
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|item| parse_deezer_track_with_source(item, "deezer_track_similar"))
                .collect()
        })
        .unwrap_or_default();

    let seed_key = format!(
        "{}::{}",
        clean_title.to_lowercase(),
        clean_artist.to_lowercase()
    );
    let mut seen_keys: HashSet<String> = HashSet::new();
    if !clean_title.is_empty() {
        seen_keys.insert(seed_key);
    }

    let mut deduped: Vec<CleanCandidateTrack> = Vec::new();
    for mut cand in raw_candidates.drain(..) {
        let key = format!(
            "{}::{}",
            cand.title.to_lowercase().trim(),
            cand.artist.to_lowercase().trim()
        );
        if seen_keys.insert(key) {
            if cand.genres.is_empty() && !seed_genres.is_empty() {
                cand.genres = seed_genres.clone();
            }
            deduped.push(cand);
        }
    }

    // Supplement with related artists' top tracks if fewer than 6 candidates from radio
    if deduped.len() < 6 {
        let related_url = format!("{}/artist/{}/related", DEEZER_API_BASE, artist_id);
        if let Some(related_json) = fetch_json(&related_url, Some(&[("limit", "4")])).await {
            let rel_ids: Vec<u64> = related_json
                .get("data")
                .and_then(|v| v.as_array())
                .map(|arr| {
                    arr.iter()
                        .filter_map(|item| item.get("id").and_then(|v| v.as_u64()))
                        .take(4)
                        .collect()
                })
                .unwrap_or_default();

            let mut join_set = tokio::task::JoinSet::new();
            for rid in rel_ids {
                join_set.spawn(fetch_artist_top_tracks(rid, 4, "deezer_track_similar"));
            }
            while let Some(res) = join_set.join_next().await {
                if let Ok(batch) = res {
                    for mut cand in batch {
                        let key = format!(
                            "{}::{}",
                            cand.title.to_lowercase().trim(),
                            cand.artist.to_lowercase().trim()
                        );
                        if seen_keys.insert(key) {
                            if cand.genres.is_empty() && !seed_genres.is_empty() {
                                cand.genres = seed_genres.clone();
                            }
                            cand.source = "deezer_track_similar".to_string();
                            deduped.push(cand);
                        }
                    }
                }
            }
        }
    }

    sort_similar_candidates_by_bpm_and_rank(&mut deduped, seed_bpm);
    deduped.truncate(max_items);
    Ok(deduped)
}

#[cfg(test)]
mod tests {
    use super::{sort_similar_candidates_by_bpm_and_rank, CleanCandidateTrack};

    #[test]
    fn clean_candidate_track_serde_defaults_work_on_minimal_json() {
        let raw = r#"{"title":"After Hours","artist":"The Weeknd","album":"After Hours","duration":361,"thumbnail":"https://example.com/a.jpg"}"#;
        let parsed: CleanCandidateTrack = serde_json::from_str(raw).unwrap();
        assert_eq!(parsed.title, "After Hours");
        assert_eq!(parsed.bpm, None);
        assert_eq!(parsed.rank, None);
        assert!(parsed.genres.is_empty());
        assert_eq!(parsed.source, "");
    }

    #[test]
    fn sorts_similar_candidates_by_closest_bpm_proximity_and_rank() {
        let mut tracks = vec![
            CleanCandidateTrack {
                title: "Fast Hype".into(),
                artist: "A".into(),
                album: "".into(),
                duration: 200,
                thumbnail: "".into(),
                bpm: Some(170.0),
                rank: Some(900_000),
                genres: vec![],
                source: "deezer_track_similar".into(),
            },
            CleanCandidateTrack {
                title: "Close BPM".into(),
                artist: "B".into(),
                album: "".into(),
                duration: 210,
                thumbnail: "".into(),
                bpm: Some(74.0),
                rank: Some(500_000),
                genres: vec![],
                source: "deezer_track_similar".into(),
            },
            CleanCandidateTrack {
                title: "No BPM".into(),
                artist: "C".into(),
                album: "".into(),
                duration: 190,
                thumbnail: "".into(),
                bpm: None,
                rank: Some(999_999),
                genres: vec![],
                source: "deezer_track_similar".into(),
            },
        ];

        sort_similar_candidates_by_bpm_and_rank(&mut tracks, Some(72.0));
        assert_eq!(tracks[0].title, "Close BPM");
        assert_eq!(tracks[1].title, "Fast Hype");
        assert_eq!(tracks[2].title, "No BPM");
    }
}
