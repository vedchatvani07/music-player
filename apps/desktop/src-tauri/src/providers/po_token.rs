use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use tokio::sync::RwLock;

const GVS_TTL: Duration = Duration::from_secs(6 * 3600);
const CONTENT_TOKEN_TTL: Duration = Duration::from_secs(15 * 60);
const CREATE_ENDPOINT: &str = "https://www.youtube.com/api/jnn/v1/Create";
const GENERATE_IT_ENDPOINT: &str = "https://www.youtube.com/api/jnn/v1/GenerateIT";

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PoTokenBundle {
    pub gvs_po_token: Option<String>,
    pub content_po_token: Option<String>,
    pub visitor_data: Option<String>,
    pub source: String,
    pub minted_at_ms: u64,
}

#[derive(Clone, Debug)]
struct CachedToken {
    token: String,
    visitor_data: Option<String>,
    minted_at: Instant,
}

#[derive(Default)]
struct PoTokenStore {
    gvs: Option<CachedToken>,
    content_by_video: HashMap<String, CachedToken>,
    last_create_failure: Option<Instant>,
    challenge_program: Option<(String, Option<String>, Instant)>,
}

static PO_STORE: OnceLock<RwLock<PoTokenStore>> = OnceLock::new();

fn store() -> &'static RwLock<PoTokenStore> {
    PO_STORE.get_or_init(|| RwLock::new(PoTokenStore::default()))
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

pub async fn set_cached_po_tokens(
    gvs_po_token: Option<String>,
    content_po_token: Option<String>,
    video_id: Option<String>,
    visitor_data: Option<String>,
) {
    let mut lock = store().write().await;
    let now = Instant::now();
    if let Some(gvs) = gvs_po_token.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) {
        lock.gvs = Some(CachedToken {
            token: gvs,
            visitor_data: visitor_data.clone(),
            minted_at: now,
        });
    }
    if let (Some(ctok), Some(vid)) = (
        content_po_token.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()),
        video_id.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()),
    ) {
        if lock.content_by_video.len() > 64 {
            lock.content_by_video.retain(|_, v| v.minted_at.elapsed() < CONTENT_TOKEN_TTL);
        }
        lock.content_by_video.insert(
            vid,
            CachedToken {
                token: ctok,
                visitor_data,
                minted_at: now,
            },
        );
    }
}

pub async fn clear_po_tokens() {
    let mut lock = store().write().await;
    *lock = PoTokenStore::default();
}

pub async fn get_active_po_tokens(video_id: Option<&str>) -> PoTokenBundle {
    let lock = store().read().await;
    let gvs = lock
        .gvs
        .as_ref()
        .filter(|e| e.minted_at.elapsed() < GVS_TTL)
        .cloned();
    let content = video_id
        .and_then(|vid| lock.content_by_video.get(vid))
        .filter(|e| e.minted_at.elapsed() < CONTENT_TOKEN_TTL)
        .cloned();

    PoTokenBundle {
        gvs_po_token: gvs.as_ref().map(|e| e.token.clone()),
        content_po_token: content.as_ref().map(|e| e.token.clone()),
        visitor_data: gvs
            .as_ref()
            .and_then(|e| e.visitor_data.clone())
            .or_else(|| content.and_then(|e| e.visitor_data)),
        source: if gvs.is_some() {
            "cached".to_string()
        } else {
            "none".to_string()
        },
        minted_at_ms: now_ms(),
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JnnChallengePayload {
    pub interpreter_url: Option<String>,
    pub interpreter_hash: Option<String>,
    pub program: String,
    pub global_name: Option<String>,
    pub client_experiments_state_encrypted: Option<String>,
}

/// Calls YouTube's `/api/jnn/v1/Create` endpoint (BgUtils attestation step 1) so the WebView
/// BotGuard interpreter or challenge runner can evaluate the program cleanly.
pub async fn fetch_jnn_create_challenge(request_key: Option<&str>) -> Result<JnnChallengePayload, String> {
    {
        let lock = store().read().await;
        if let Some((ref prog, ref interp, ref at)) = lock.challenge_program {
            if at.elapsed() < Duration::from_secs(1200) && !prog.is_empty() {
                return Ok(JnnChallengePayload {
                    interpreter_url: interp.clone(),
                    interpreter_hash: None,
                    program: prog.clone(),
                    global_name: Some("bgChallenge".to_string()),
                    client_experiments_state_encrypted: None,
                });
            }
        }
        if let Some(fail_at) = lock.last_create_failure {
            if fail_at.elapsed() < Duration::from_secs(30) {
                return Err("PO attestation cooling down".to_string());
            }
        }
    }

    let client = super::ipv4_affinity::get_dual_stack_client();
    let payload = serde_json::json!({
        "requestKey": request_key.unwrap_or("O43z0dpjhgX20SCx4KAo"),
        "context": {
            "client": {
                "clientName": "WEB",
                "clientVersion": "2.20250101.00.00",
                "hl": "en",
                "gl": "US"
            }
        }
    });

    let resp = match client
        .post(CREATE_ENDPOINT)
        .header(reqwest::header::CONTENT_TYPE, "application/json")
        .header(
            reqwest::header::USER_AGENT,
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        )
        .header("Origin", "https://www.youtube.com")
        .header("Referer", "https://www.youtube.com/")
        .timeout(Duration::from_secs(4))
        .json(&payload)
        .send()
        .await
    {
        Ok(r) => r,
        Err(e) => {
            store().write().await.last_create_failure = Some(Instant::now());
            return Err(format!("Create network failure: {}", e));
        }
    };

    if !resp.status().is_success() {
        store().write().await.last_create_failure = Some(Instant::now());
        return Err(format!("Create returned HTTP {}", resp.status()));
    }

    let json: Value = resp.json().await.map_err(|e| e.to_string())?;
    let interp_url = json
        .pointer("/interpreterUrl/privateDoNotAccessOrElseTrustedResourceUrlWrappedValue")
        .or_else(|| json.pointer("/interpreterUrl/wrappedValue"))
        .or_else(|| json.get("interpreterUrl"))
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let program = json
        .get("program")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();

    if program.is_empty() {
        store().write().await.last_create_failure = Some(Instant::now());
        return Err("Empty BotGuard challenge program".to_string());
    }

    store().write().await.challenge_program = Some((program.clone(), interp_url.clone(), Instant::now()));

    Ok(JnnChallengePayload {
        interpreter_url: interp_url,
        interpreter_hash: json
            .get("interpreterHash")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string()),
        program,
        global_name: json
            .get("globalName")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string()),
        client_experiments_state_encrypted: json
            .get("clientExperimentsStateEncrypted")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string()),
    })
}

/// Calls YouTube's `/api/jnn/v1/GenerateIT` endpoint (BgUtils attestation step 2) using a
/// BotGuard response blob + binding identifier (`visitorData` for GVS or `videoId` for content),
/// caching the resulting PO token automatically.
pub async fn generate_integrity_token(
    request_key: &str,
    botguard_response: &str,
    identifier: Option<&str>,
    is_content_token: bool,
    visitor_data: Option<&str>,
) -> Result<String, String> {
    let client = super::ipv4_affinity::get_dual_stack_client();
    let mut body = serde_json::json!({
        "requestKey": request_key,
        "botguardResponse": botguard_response,
    });
    if let Some(id) = identifier {
        body["identifier"] = Value::String(id.to_string());
    }

    let resp = client
        .post(GENERATE_IT_ENDPOINT)
        .header(reqwest::header::CONTENT_TYPE, "application/json")
        .header(
            reqwest::header::USER_AGENT,
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        )
        .header("Origin", "https://www.youtube.com")
        .header("Referer", "https://www.youtube.com/")
        .timeout(Duration::from_secs(4))
        .json(&body)
        .send()
        .await
        .map_err(|e| format!("GenerateIT network failure: {}", e))?;

    if !resp.status().is_success() {
        return Err(format!("GenerateIT returned HTTP {}", resp.status()));
    }

    let json: Value = resp.json().await.map_err(|e| e.to_string())?;
    let token = json
        .get("integrityToken")
        .or_else(|| json.get("poToken"))
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "GenerateIT returned empty integrityToken".to_string())?;

    if is_content_token {
        set_cached_po_tokens(
            None,
            Some(token.clone()),
            identifier.map(|s| s.to_string()),
            visitor_data.map(|s| s.to_string()),
        )
        .await;
    } else {
        set_cached_po_tokens(
            Some(token.clone()),
            None,
            None,
            visitor_data.or(identifier).map(|s| s.to_string()),
        )
        .await;
    }

    Ok(token)
}
