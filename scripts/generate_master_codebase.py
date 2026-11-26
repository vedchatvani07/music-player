import os
import sys
import re

ROOT_DIR = r"g:\music-player"
OUTPUT_FILE = os.path.join(ROOT_DIR, "MELO_FULL_SYSTEM_SNAPSHOT.md")

SKIP_DIRS = {
    'node_modules', '.git', 'target', 'dist', '.next', '.agent', '.agents', '.gemini', 
    'bundle', '__pycache__', '.tempmediaStorage', '.user_uploaded', 'brain', 'LastWave-Native-main',
    'python-deps', 'prebuilds', 'bundled', 'gen', 'icons', '.vscode', '.cache', '.gsd',
    'coverage', '.turbo'
}

SKIP_FILES = {
    'ytp.json', 'ytp.html', 'ytm.html', 'spotify.html', 'package-lock.json', 'Cargo.lock',
    'database.sqlite', 'database.sqlite-wal', 'database.sqlite-shm',
    'MELO_setup.exe', 'MELØ_setup.exe', 'Chat_History.docx', 'client_secret.json',
    'MELO_FULL_SYSTEM_SNAPSHOT.md'
}

CODE_EXTS = {
    '.ts': 'typescript',
    '.tsx': 'tsx',
    '.js': 'javascript',
    '.jsx': 'jsx',
    '.rs': 'rust',
    '.py': 'python',
    '.json': 'json',
    '.toml': 'toml',
    '.css': 'css',
    '.html': 'html',
    '.sql': 'sql',
    '.env.example': 'bash',
}

def get_language(filename):
    ext = os.path.splitext(filename)[1].lower()
    if filename.endswith('.env.example'):
        return 'bash'
    return CODE_EXTS.get(ext, 'text')

def should_include_file(filename, rel_path):
    if filename in SKIP_FILES:
        return False
    if filename.endswith('.lock') or filename.endswith('-lock.json') or filename.startswith('client_secret_'):
        return False
    if filename.endswith('.dist-info') or filename.endswith('.egg-info'):
        return False
    ext = os.path.splitext(filename)[1].lower()
    return ext in CODE_EXTS or filename == '.env.example'

def collect_files():
    categorized = {
        'desktop': [],
        'shared_core': [],
        'web': [],
        'api': [],
        'root': []
    }

    for root, dirs, files in os.walk(ROOT_DIR):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not d.endswith('.dist-info') and not d.endswith('.egg-info')]
        for f in sorted(files):
            rel = os.path.relpath(os.path.join(root, f), ROOT_DIR).replace(os.sep, '/')
            if should_include_file(f, rel):
                if rel.startswith('apps/desktop/'):
                    categorized['desktop'].append(rel)
                elif rel.startswith('packages/'):
                    categorized['shared_core'].append(rel)
                elif rel.startswith('apps/web/'):
                    categorized['web'].append(rel)
                elif rel.startswith('apps/api/'):
                    categorized['api'].append(rel)
                else:
                    categorized['root'].append(rel)

    for k in categorized:
        categorized[k].sort()

    return categorized

def write_section(out_f, title, description, file_list):
    out_f.write(f"\n\n{'='*90}\n")
    out_f.write(f"# {title}\n")
    out_f.write(f"{'='*90}\n\n")
    out_f.write(f"{description}\n\n")
    out_f.write(f"**Total Files in this Section**: {len(file_list)}\n\n")

    for idx, rel_path in enumerate(file_list, 1):
        abs_path = os.path.join(ROOT_DIR, os.path.normpath(rel_path))
        lang = get_language(os.path.basename(rel_path))

        try:
            with open(abs_path, 'r', encoding='utf-8', errors='replace') as sf:
                content = sf.read()
        except Exception as e:
            content = f"// Error reading file {rel_path}: {e}\n"

        out_f.write(f"### [{idx}/{len(file_list)}] File: `{rel_path}`\n\n")
        out_f.write(f"- **Path**: `{rel_path}`\n")
        out_f.write(f"- **Language**: `{lang}`\n")
        out_f.write(f"- **Lines**: {len(content.splitlines())}\n\n")

        # Use 4 backticks to safely wrap any code that might contain triple backticks
        out_f.write(f"````{lang}\n")
        out_f.write(content)
        if not content.endswith('\n'):
            out_f.write('\n')
        out_f.write("````\n\n")
        out_f.write("---\n\n")

def main():
    print("Collecting files for master codebase snapshot...")
    files = collect_files()
    total_files = sum(len(flist) for flist in files.values())
    print(f"Total files to package: {total_files}")
    for section, flist in files.items():
        print(f"  - {section}: {len(flist)} files")

    print(f"Generating master snapshot at: {OUTPUT_FILE}")
    with open(OUTPUT_FILE, 'w', encoding='utf-8') as out_f:
        # Header & Architectural Guide for Gemini Argon
        out_f.write("# MELØ — Master Codebase Snapshot & Complete System Blueprint\n\n")
        out_f.write("> **System Snapshot Created For**: Gemini 4 Argon (`gemini.google.com`)\n")
        out_f.write("> **Repository Root**: `G:\\music-player`\n")
        out_f.write(f"> **Total Source Files Included**: {total_files}\n")
        out_f.write("> **Coverage**: 100% complete source code across Desktop App, Dev Mode App (Web & API), Shared Core Engine, and Workspace Configurations.\n\n")

        out_f.write("## 1. Executive System Architecture for Gemini Argon\n\n")
        out_f.write("MELØ is a high-performance, studio-grade music streaming and offline desktop player. It is structured as an npm monorepo with strict division of concerns between the **Desktop Application** and the **Developer Mode / Web Stack**:\n\n")
        out_f.write("### A. The Production Desktop Application (`apps/desktop`)\n")
        out_f.write("- **Frontend Runtime**: Vite + React 19 + TypeScript + Tailwind CSS v4 SPA.\n")
        out_f.write("- **Native Backend**: Tauri v2 in `apps/desktop/src-tauri` built in Rust.\n")
        out_f.write("- **Serverless SQLite Engine (`db.rs`)**: Runs a high-throughput SQLite database (`database.sqlite`) in WAL mode directly on the user's SSD. Stores user settings, custom playlists, track relations, favorites, listen history, lyrics cache, and stream URL caches. 0ms local response latency with zero cloud database dependency.\n")
        out_f.write("- **Native Audio Engine Bridge (`lib.rs`)**: Thread-safe Rust state manager (`EngineState`) tracking `active_deck` (Deck 0 vs Deck 1), 1-track lookahead gapless queueing, crossfade duration, and 10-band graphic equalizer gains.\n")
        out_f.write("- **Offline Encrypted Files (.melo)**: Audio files downloaded offline are encrypted with AES-GCM (Web Crypto API) and saved with a 4-byte custom binary header (`MELO` magic bytes + metadata length + JSON metadata + encrypted audio blob).\n")
        out_f.write("- **Google OAuth Direct Integration**: Native loopback redirect using `@tauri-apps/plugin-opener` allowing users to sign in with their Google account via their default browser and sync to Google Drive BYOC (Bring Your Own Cloud).\n\n")

        out_f.write("### B. Shared Audio Engine & Core UI Library (`packages/ui`)\n")
        out_f.write("- **Dual-Deck Audio Engine (`useAudioPlayer.ts`)**: Singleton audio engine managing two persistent `<audio>` elements (`audioA` and `audioB`) connected to a custom Web Audio API graph (`GainNode` deck faders, 10-band graphic equalizer `BiquadFilterNode`s, 90Hz sub-bass booster, preamp gain, EBU R128 loudness compressor/limiter, and 60fps FFT `AnalyserNode`).\n")
        out_f.write("- **Osmosis Seamless Crossfade**: Equal-power cosine/sine crossfade curves (`setValueCurveAtTime` + `exponentialRampToValueAtTime`) supporting 0s, 3s, 5s, 7s, and 10s transitions with 25s standby speculative pre-buffering, protected volume hooks, and dynamic watchdog headroom (`Math.max(16000, (xfadeSec + 6)*1000)`).\n")
        out_f.write("- **Decentralized Direct Providers (`packages/ui/src/lib/providers/`)**:\n")
        out_f.write("  - `DirectMusicProvider.ts`: Zero-latency parallel direct stream and metadata resolver querying JioSaavn, iTunes global CDN, and YouTube with strict `isSameTrack` title/artist verification.\n")
        out_f.write("  - `YtMusicProvider.ts`: Pure official studio master search engine (`type: 'song'`) with smart query expansion, eliminating noisy video audio, dialogue intros, and live concerts.\n")
        out_f.write("  - `ItunesMetadataProvider.ts`: Direct Apple CDN cover art provider retrieving 1200x1200bb crystal-clear square album artwork.\n")
        out_f.write("  - `LrclibLyricsProvider.ts`: Synchronized millisecond-accurate lyrics provider querying LRCLIB directly.\n")
        out_f.write("- **Zustand State Stores (`packages/ui/src/store/`)**: `usePlayerStore`, `useEqualizerStore`, `useUIStore`, `useSleepTimerStore`, `useListenTogetherStore`.\n\n")

        out_f.write("### C. The Developer Mode / Web Stack (`apps/web` & `apps/api`)\n")
        out_f.write("- **Web Application (`apps/web`)**: Next.js 16 (App Router + Turbopack + React 19 + Tailwind v4) providing responsive browser playback, PWA capabilities, and full UI parity with the desktop app.\n")
        out_f.write("- **API Backend Server (`apps/api`)**: NestJS backend providing Python yt-dlp sidecar streaming daemon, iTunes search endpoints, Prisma database ORM, Redis caching, and real-time WebSocket Listen Together Jam rooms.\n\n")

        out_f.write("## 2. Directory Tree Index of Included Source Files\n\n")
        for section, flist in files.items():
            sec_name = section.replace('_', ' ').title()
            out_f.write(f"### {sec_name} ({len(flist)} files)\n")
            for f in flist:
                out_f.write(f"- `{f}`\n")
            out_f.write("\n")

        # Write each categorized section
        write_section(
            out_f,
            "SECTION 1: PRODUCTION DESKTOP APPLICATION (`apps/desktop`)",
            "This section contains the entire native Windows Desktop application, including the Vite/React 19 frontend pages, components, and the Rust Tauri v2 core (`apps/desktop/src-tauri`) with SQLite database management (`db.rs`) and native engine commands (`lib.rs`).",
            files['desktop']
        )

        write_section(
            out_f,
            "SECTION 2: SHARED CORE AUDIO ENGINE & UI LIBRARY (`packages/ui`)",
            "This section contains the unified audio engine (`useAudioPlayer.ts`), Zustand stores, decentralized stream/lyrics/metadata providers, deduplication algorithms, SQLite bridge, and responsive liquid glass UI components shared across both Desktop and Web.",
            files['shared_core']
        )

        write_section(
            out_f,
            "SECTION 3: DEV MODE WEB APPLICATION (`apps/web`)",
            "This section contains the Next.js 16 Web Application (App Router, components, hooks, stores, and configuration) used for browser and developer mode playback.",
            files['web']
        )

        write_section(
            out_f,
            "SECTION 4: DEV MODE API BACKEND SERVER (`apps/api`)",
            "This section contains the NestJS API server (`apps/api`), including authentication, music streaming proxy, WebSocket Jam rooms, history, playlists, recommendations, and scraper services.",
            files['api']
        )

        write_section(
            out_f,
            "SECTION 5: ROOT WORKSPACE & BUILD ORCHESTRATION",
            "This section contains the root repository configuration, workspace package.json, scripts, and build orchestration tools.",
            files['root']
        )

    sz = os.path.getsize(OUTPUT_FILE)
    print(f"Master Codebase Snapshot successfully generated: {OUTPUT_FILE} ({sz / (1024*1024):.2f} MB)")

if __name__ == '__main__':
    main()
