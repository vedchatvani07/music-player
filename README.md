<div align="center">

# MELØ

**Listen Differently.**

A local-first desktop & mobile music player for **Windows, macOS & Android** — **100% free**, with **zero ads**, **zero subscriptions**, and **instant offline & synced playback**.

[![Latest Release](https://img.shields.io/github/v/release/vedchatvani07/music-player?style=for-the-badge&label=Download%20v1.0.0&color=1DB954)](https://github.com/vedchatvani07/music-player/releases/latest)
[![Platforms](https://img.shields.io/badge/Platforms-Windows%20%7C%20macOS%20%7C%20Android-0078D6?style=for-the-badge)](https://github.com/vedchatvani07/music-player/releases/latest)

</div>

---

## Download & Install

Grab installers for your devices on the [**Latest Release**](https://github.com/vedchatvani07/music-player/releases/latest) page:

- **Windows (x64):** Download **`MELØ_setup.exe`** and run the installer. *(If Windows Defender SmartScreen appears on first launch, click **More info** → **Run anyway**.)*
- **macOS (Universal Apple Silicon & Intel):** Download **`MELØ_universal.dmg`**, drag **MELØ** to Applications.
- **Android (ARM64):** Download **`app-release.apk`** and install. Both Desktop and Android include automatic release update checks.

---

## Key Features

- **Stream & Offline Downloads:** Instant playback with smart caching, one-tap offline downloads, and local device audio scanning.
- **Wavelength:** Shared listening rooms connecting Desktop and Android listeners in real time with shared queues and low-latency playback sync.
- **MELØ Cloud Sync (Optional):** Sign in optionally to synchronize favorites, followed artists, playlists, music taste preferences, and lyric styles across all your devices.
- **OLED Cinema Mode & Living Cover:** Animated ambient artwork paired with 13 interactive synced lyric styles and AURØ edge ambience on Desktop.
- **Local Privacy:** Zero ads, zero behavioral analytics, and full offline library retention even if you sign out.

---

## For Developers

### Workspace Layout
- `apps/desktop` — Tauri v2 + Rust audio/SQLite backend & React frontend
- `packages/ui` — Shared React UI components, Cloud Sync client, and Wavelength relay
- `apps/mobile` — Pure Dart / Flutter pitch-black OLED Android app (`just_audio`, `audio_service`, Drift SQLite)
- `workers/jam-room` — Cloudflare Worker + Durable Object Wavelength relay + D1 Cloud Sync API

### Local Commands
```bash
# Desktop UI tests, typecheck & Vite build
npm install --workspaces --include-workspace-root --ignore-scripts
npm run test:ui
npm --workspace=apps/desktop run build

# Cloudflare Worker tests & deploy dry-run
cd workers/jam-room && npx vitest run && npx wrangler deploy --dry-run

# Mobile static analysis & tests
cd apps/mobile && flutter analyze --no-fatal-infos && flutter test
```
