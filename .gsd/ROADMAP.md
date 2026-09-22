# ROADMAP.md

> **Current Milestone**: MELO Desktop MVP (Native App)
> **Goal**: To build a standalone native desktop executable of MELO using Tauri, `libmpv`, and a decentralized scraping engine.

## Must-Haves
- [ ] Tauri monorepo initialization
- [ ] `libmpv` Rust audio engine integration
- [ ] Provider Fallback Architecture (`yt-dlp` sidecar -> `youtubei.js`)
- [ ] Exact UI and feature port of the existing React application
- [ ] Desktop integrations (System Tray, Media Keys, OTA updater)

## Phases

### Phase 1: Foundation & Monorepo Initialization
**Status**: ⬜ Not Started
**Objective**: Create the new Tauri project folder using a Monorepo structure. Ensure all React/Tailwind/Lucide dependencies are scaffolded correctly within `packages/ui`.

### Phase 2: UI & Legacy Porting
**Status**: ⬜ Not Started
**Objective**: Port the exact React components, Tailwind styling, visualizer, and custom offline `.melo` download features into the new frontend structure.

### Phase 3: Rust Core & Audio Engine
**Status**: ⬜ Not Started
**Objective**: Implement the SQLite database connection, Media Controls (`souvlaki`), System Tray logic, and integrate the **`libmpv`** audio engine in Rust for gapless playback.

### Phase 4: Decentralized Scraping Engine
**Status**: ⬜ Not Started
**Objective**: Implement the Tauri **Sidecar** architecture for `yt-dlp`, write the `youtubei.js` fallback mechanism, and wire up the `ItunesMetadataProvider` and `LRCLIB`.

### Phase 5: Sync, OTA, & CI/CD
**Status**: ⬜ Not Started
**Objective**: Implement Google Drive OAuth sync, configure Tauri's built-in OTA Auto-Updater, and set up GitHub Actions for cross-compiling to Windows, Mac, and Linux.
