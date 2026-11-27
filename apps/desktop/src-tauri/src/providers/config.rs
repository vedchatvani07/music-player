use serde::{Deserialize, Serialize};
use std::sync::OnceLock;
use std::time::Duration;
use tokio::sync::RwLock;

pub const DEFAULT_PROVIDERS_CONFIG_URL: &str =
    "https://raw.githubusercontent.com/vedchatvani07/music-player/main/providers.json";

pub const EMBEDDED_PROVIDERS_JSON: &str = include_str!("../../../../../providers.json");

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct YouTubeClientConfig {
    pub name: String,
    #[serde(rename = "clientId")]
    pub client_id: String,
    #[serde(rename = "clientVersion")]
    pub client_version: String,
    #[serde(rename = "userAgent")]
    pub user_agent: String,
    #[serde(rename = "deviceMake", default)]
    pub device_make: Option<String>,
    #[serde(rename = "deviceModel", default)]
    pub device_model: Option<String>,
    #[serde(rename = "osName", default)]
    pub os_name: Option<String>,
    #[serde(rename = "osVersion", default)]
    pub os_version: Option<String>,
    #[serde(rename = "androidSdkVersion", default)]
    pub android_sdk_version: Option<u32>,
    #[serde(rename = "embedUrl", default)]
    pub embed_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct YouTubeConfig {
    pub clients: Vec<YouTubeClientConfig>,
    #[serde(rename = "itagPriority")]
    pub itag_priority: Vec<u64>,
    #[serde(rename = "cookieItagPriority", default)]
    pub cookie_itag_priority: Vec<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct JioSaavnConfig {
    #[serde(rename = "apiBase")]
    pub api_base: String,
    pub referer: String,
    #[serde(rename = "preferredBitrate")]
    pub preferred_bitrate: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PipedConfig {
    #[serde(default)]
    pub instances: Vec<String>,
    #[serde(rename = "instancesDirectoryUrl", default)]
    pub instances_directory_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RadioConfig {
    #[serde(default)]
    pub servers: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProvidersConfig {
    pub version: u64,
    #[serde(rename = "updatedAt")]
    pub updated_at: String,
    pub youtube: YouTubeConfig,
    pub jiosaavn: JioSaavnConfig,
    #[serde(default)]
    pub piped: Option<PipedConfig>,
    #[serde(default)]
    pub radio: Option<RadioConfig>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProvidersConfigStatus {
    pub version: u64,
    #[serde(rename = "updatedAt")]
    pub updated_at: String,
    #[serde(rename = "syncedAt")]
    pub synced_at: Option<String>,
    #[serde(rename = "remoteUrl")]
    pub remote_url: Option<String>,
    #[serde(rename = "activeYouTubeClients")]
    pub active_youtube_clients: Vec<String>,
}

static PROVIDERS_CONFIG: OnceLock<RwLock<ProvidersConfig>> = OnceLock::new();
static LAST_SYNCED_AT: OnceLock<RwLock<Option<String>>> = OnceLock::new();

fn get_config_lock() -> &'static RwLock<ProvidersConfig> {
    PROVIDERS_CONFIG.get_or_init(|| {
        let default_cfg: ProvidersConfig = serde_json::from_str(EMBEDDED_PROVIDERS_JSON)
            .expect("embedded providers.json must be valid JSON");
        RwLock::new(default_cfg)
    })
}

fn get_synced_at_lock() -> &'static RwLock<Option<String>> {
    LAST_SYNCED_AT.get_or_init(|| RwLock::new(None))
}

pub async fn get_providers_config() -> ProvidersConfig {
    get_config_lock().read().await.clone()
}

pub async fn init_from_db_or_embedded(conn: &rusqlite::Connection) {
    let embedded_cfg: ProvidersConfig = match serde_json::from_str(EMBEDDED_PROVIDERS_JSON) {
        Ok(c) => c,
        Err(_) => return,
    };

    let db_json = conn.query_row(
        "SELECT value FROM settings WHERE key = 'providers_config_json'",
        [],
        |r| r.get::<_, String>(0),
    ).ok();

    let mut applied_cfg = embedded_cfg.clone();

    if let Some(json_str) = db_json {
        if let Ok(db_cfg) = serde_json::from_str::<ProvidersConfig>(&json_str) {
            if db_cfg.version >= embedded_cfg.version && !db_cfg.youtube.clients.is_empty() {
                applied_cfg = db_cfg;
            }
        }
    }

    let mut lock = get_config_lock().write().await;
    *lock = applied_cfg;

    let synced_at = conn.query_row(
        "SELECT value FROM settings WHERE key = 'providers_config_synced_at'",
        [],
        |r| r.get::<_, String>(0),
    ).ok();

    let mut sync_lock = get_synced_at_lock().write().await;
    *sync_lock = synced_at;
}

pub async fn apply_config(cfg: ProvidersConfig, synced_at: Option<String>) {
    let mut lock = get_config_lock().write().await;
    *lock = cfg;
    let mut sync_lock = get_synced_at_lock().write().await;
    *sync_lock = synced_at;
}

pub async fn fetch_remote_config(remote_url: &str) -> Result<(ProvidersConfig, String, String), String> {
    let mut target_url = remote_url.trim();
    if target_url.is_empty() {
        target_url = DEFAULT_PROVIDERS_CONFIG_URL;
    }

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(5))
        .build()
        .map_err(|e| format!("Failed to create HTTP client: {}", e))?;

    let resp = client.get(target_url)
        .header(reqwest::header::USER_AGENT, "MELO-Desktop-ConfigSync/1.0")
        .send()
        .await
        .map_err(|e| format!("Failed to fetch remote providers.json: {}", e))?;

    if !resp.status().is_success() {
        return Err(format!("Remote server returned HTTP {}", resp.status()));
    }

    let text = resp.text().await.map_err(|e| format!("Failed to read response body: {}", e))?;
    let new_cfg: ProvidersConfig = serde_json::from_str(&text)
        .map_err(|e| format!("Invalid providers.json format: {}", e))?;

    if new_cfg.youtube.clients.is_empty() {
        return Err("Remote configuration contains no YouTube clients".to_string());
    }

    let now_str = chrono_iso_now();
    Ok((new_cfg, text, now_str))
}

pub async fn get_status(remote_url: Option<String>) -> ProvidersConfigStatus {
    let cfg = get_config_lock().read().await;
    let synced_at = get_synced_at_lock().read().await.clone();

    ProvidersConfigStatus {
        version: cfg.version,
        updated_at: cfg.updated_at.clone(),
        synced_at,
        remote_url: remote_url.or_else(|| Some(DEFAULT_PROVIDERS_CONFIG_URL.to_string())),
        active_youtube_clients: cfg.youtube.clients.iter().map(|c| c.name.clone()).collect(),
    }
}

fn chrono_iso_now() -> String {
    let dur = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default();
    let secs = dur.as_secs();
    format!("{}-00:00", secs)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_embedded_providers_json_validity() {
        let cfg: ProvidersConfig = serde_json::from_str(EMBEDDED_PROVIDERS_JSON)
            .expect("Embedded providers.json must parse into ProvidersConfig");
        assert!(cfg.version >= 2);
        assert!(!cfg.youtube.clients.is_empty());
        assert_eq!(cfg.youtube.clients[0].name, "VISIONOS", "VISIONOS must be client #1 in providers.json");
        assert_eq!(cfg.youtube.itag_priority[0], 251, "itag 251 (Opus 160k) must be #1 priority");
        assert!(cfg.piped.is_some(), "Piped config should be present");
        assert!(cfg.radio.is_some(), "Radio config should be present");
    }
}
