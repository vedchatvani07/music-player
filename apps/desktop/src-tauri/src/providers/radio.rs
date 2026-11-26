use serde::{Deserialize, Serialize};
use std::time::Duration;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RadioStation {
    #[serde(rename = "stationuuid")]
    pub id: String,
    pub name: String,
    #[serde(rename = "url_resolved")]
    pub url_resolved: String,
    pub favicon: Option<String>,
    pub tags: Option<String>,
    pub country: Option<String>,
    pub countrycode: Option<String>,
    pub bitrate: Option<u32>,
    pub codec: Option<String>,
    pub votes: Option<i64>,
}

fn get_default_servers() -> Vec<String> {
    vec![
        "https://de1.api.radio-browser.info".to_string(),
        "https://at1.api.radio-browser.info".to_string(),
        "https://nl1.api.radio-browser.info".to_string(),
    ]
}

pub async fn search_radio_stations(
    query: Option<String>,
    tag: Option<String>,
    country: Option<String>,
    limit: Option<u32>,
) -> Result<Vec<RadioStation>, String> {
    let cfg = super::config::get_providers_config().await;
    let servers = match cfg.radio {
        Some(ref r) if !r.servers.is_empty() => r.servers.clone(),
        _ => get_default_servers(),
    };

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_millis(2500))
        .timeout(Duration::from_millis(4500))
        .build()
        .map_err(|e| e.to_string())?;

    let limit_str = limit.unwrap_or(30).to_string();

    let mut query_params: Vec<(&str, &str)> = Vec::new();
    let q_trimmed;
    if let Some(ref q) = query {
        q_trimmed = q.trim();
        if !q_trimmed.is_empty() {
            query_params.push(("name", q_trimmed));
        }
    }
    let t_trimmed;
    if let Some(ref t) = tag {
        t_trimmed = t.trim();
        if !t_trimmed.is_empty() {
            query_params.push(("tag", t_trimmed));
        }
    }
    let c_trimmed;
    if let Some(ref c) = country {
        c_trimmed = c.trim();
        if !c_trimmed.is_empty() {
            query_params.push(("countrycode", c_trimmed));
        }
    }
    query_params.push(("limit", limit_str.as_str()));
    query_params.push(("order", "votes"));
    query_params.push(("reverse", "true"));
    query_params.push(("hidebroken", "true"));

    let mut last_err = String::from("No radio servers available");

    for server in &servers {
        let clean_server = server.trim_end_matches('/');
        let url = format!("{}/json/stations/search", clean_server);

        let resp_res = client
            .get(&url)
            .query(&query_params)
            .header(reqwest::header::USER_AGENT, "MELO-Desktop/1.0")
            .send()
            .await;

        match resp_res {
            Ok(resp) if resp.status().is_success() => {
                if let Ok(mut stations) = resp.json::<Vec<RadioStation>>().await {
                    stations.retain(|s| !s.url_resolved.trim().is_empty() && s.url_resolved.starts_with("http"));
                    return Ok(stations);
                }
            }
            Ok(resp) => {
                last_err = format!("Radio server {} returned HTTP {}", clean_server, resp.status());
            }
            Err(e) => {
                last_err = format!("Radio server {} error: {}", clean_server, e);
            }
        }
    }

    Err(last_err)
}

pub async fn register_radio_click(station_id: &str) -> Result<(), String> {
    let clean_id = station_id.trim();
    if clean_id.is_empty() {
        return Ok(());
    }

    let cfg = super::config::get_providers_config().await;
    let servers = match cfg.radio {
        Some(ref r) if !r.servers.is_empty() => r.servers.clone(),
        _ => get_default_servers(),
    };

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_millis(2000))
        .timeout(Duration::from_millis(3000))
        .build()
        .map_err(|e| e.to_string())?;

    for server in &servers {
        let clean_server = server.trim_end_matches('/');
        let url = format!("{}/json/url/{}", clean_server, clean_id);
        if let Ok(resp) = client
            .post(&url)
            .header(reqwest::header::USER_AGENT, "MELO-Desktop/1.0")
            .send()
            .await
        {
            if resp.status().is_success() {
                return Ok(());
            }
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn test_radio_search_smoke() {
        let res = search_radio_stations(Some("lofi".to_string()), None, None, Some(5)).await;
        match res {
            Ok(stations) => {
                eprintln!("[RADIO SMOKE] Success: found {} stations", stations.len());
                assert!(!stations.is_empty(), "Should find at least one station");
                assert!(!stations[0].url_resolved.is_empty(), "Station should have resolved stream url");
            }
            Err(e) => {
                eprintln!("[RADIO SMOKE] Error: {}", e);
            }
        }
    }
}
