use std::path::Path;

pub async fn resolve_indie_stream(
    ytdlp_bin: &Path,
    title: &str,
    artist: &str,
) -> Result<(String, String), String> {
    let clean_title = title.trim();
    let clean_artist = artist.trim();
    if clean_title.is_empty() {
        return Err("Title cannot be empty".to_string());
    }

    let search_target = format!("scsearch1:{} {}", clean_title, clean_artist);
    let mut cmd = tokio::process::Command::new(ytdlp_bin);
    let args = [
        "--force-ipv4",
        "-f",
        "bestaudio",
        "--print",
        "%(url)s",
        "--print",
        "%(http_headers)j",
        "--no-playlist",
        "--no-warnings",
        "--no-check-certificates",
        "--socket-timeout",
        "8",
        &search_target,
    ];
    cmd.args(&args);
    cmd.stdout(std::process::Stdio::piped());
    cmd.stderr(std::process::Stdio::piped());
    cmd.kill_on_drop(true);

    #[cfg(windows)]
    {
        const CREATE_NO_WINDOW: u32 = 0x08000000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let child = cmd.spawn().map_err(|e| format!("Failed to spawn yt-dlp for indie search: {}", e))?;
    let timeout_duration = std::time::Duration::from_secs(9);

    let output = match tokio::time::timeout(timeout_duration, child.wait_with_output()).await {
        Ok(res) => res.map_err(|e| e.to_string())?,
        Err(_) => {
            return Err("Indie search timed out".to_string());
        }
    };

    if !output.status.success() {
        let err_text = String::from_utf8_lossy(&output.stderr);
        return Err(format!("Indie extract failed: {}", err_text));
    }

    let stdout_text = String::from_utf8_lossy(&output.stdout);
    let lines: Vec<&str> = stdout_text.lines().map(|l| l.trim()).filter(|l| !l.is_empty()).collect();
    if lines.is_empty() {
        return Err("No stream URL in indie search output".to_string());
    }

    let stream_url = lines[0].to_string();
    let quality_tag = if stream_url.contains("sndcdn.com") || search_target.starts_with("scsearch") {
        "SoundCloud · 160k".to_string()
    } else {
        "Indie Stream".to_string()
    };

    Ok((stream_url, quality_tag))
}
