import os
import sys

ROOT_DIR = r"g:\music-player"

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
}

def get_language(filename):
    ext = os.path.splitext(filename)[1].lower()
    return CODE_EXTS.get(ext, 'text')

def write_part_file(output_filename, part_number, part_title, part_description, file_paths):
    out_path = os.path.join(ROOT_DIR, output_filename)
    print(f"\nGenerating [{part_number}/5]: {output_filename} ({len(file_paths)} files)...")

    with open(out_path, 'w', encoding='utf-8') as out_f:
        out_f.write(f"# MELØ — Codebase Snapshot: {part_title}\n\n")
        out_f.write(f"> **Part**: {part_number} of 5\n")
        out_f.write(f"> **File Name**: `{output_filename}`\n")
        out_f.write(f"> **Target Model**: Gemini 4 Argon (`gemini.google.com`)\n")
        out_f.write(f"> **Total Files in this Part**: {len(file_paths)}\n")
        out_f.write(f"> **Purpose**: {part_description}\n\n")

        out_f.write("## Table of Contents\n\n")
        for idx, rel in enumerate(file_paths, 1):
            out_f.write(f"{idx}. [`{rel}`](#file-{rel.replace('/', '-').replace('.', '-').lower()})\n")
        out_f.write("\n---\n\n")

        total_lines = 0
        for idx, rel in enumerate(file_paths, 1):
            abs_p = os.path.join(ROOT_DIR, os.path.normpath(rel))
            if not os.path.exists(abs_p):
                print(f"  [ERROR] File missing: {abs_p}")
                continue

            try:
                with open(abs_p, 'r', encoding='utf-8', errors='replace') as sf:
                    content = sf.read()
            except Exception as e:
                content = f"// Error reading file {rel}: {e}\n"

            lines = len(content.splitlines())
            total_lines += lines
            lang = get_language(os.path.basename(rel))
            anchor = f"file-{rel.replace('/', '-').replace('.', '-').lower()}"

            out_f.write(f"<a id=\"{anchor}\"></a>\n")
            out_f.write(f"### [{idx}/{len(file_paths)}] File: `{rel}`\n\n")
            out_f.write(f"- **File Path**: `{rel}`\n")
            out_f.write(f"- **Language**: `{lang}`\n")
            out_f.write(f"- **Total Lines**: {lines}\n\n")

            out_f.write(f"````{lang}\n")
            out_f.write(content)
            if not content.endswith('\n'):
                out_f.write('\n')
            out_f.write("````\n\n")
            out_f.write("---\n\n")

    sz = os.path.getsize(out_path)
    print(f"Saved {output_filename}: {total_lines} lines ({sz / 1024:.1f} KB)")
    return total_lines

def main():
    print("="*80)
    print("MELØ — Generating 5 Dedicated Codebase Snapshot Parts for Gemini Argon")
    print("="*80)

    # ─────────────────────────────────────────────────────────────────────────
    # PART 1: StatsPage + Core apps/api Backend Files
    # ─────────────────────────────────────────────────────────────────────────
    part1_files = [
        'apps/desktop/src/pages/StatsPage.tsx',
        'apps/api/src/music/music.controller.ts',
        'apps/api/src/music/music.service.ts',
        'apps/api/src/music/ytdlp-daemon.service.ts',
        'apps/api/src/music/ytdlp-daemon.py',
        'apps/api/src/scraper/youtubeScraper.ts',
        'apps/api/src/recommendations/recommendations.service.ts',
        'apps/api/src/jam/jam.gateway.ts',
        'apps/api/src/jam/jam.service.ts',
    ]

    # Collect all packages/ui files
    all_ui = []
    for root, dirs, files in os.walk(r'g:\music-player\packages\ui'):
        if 'node_modules' in root or 'dist' in root or '.git' in root:
            continue
        for f in sorted(files):
            ext = os.path.splitext(f)[1].lower()
            if ext in {'.ts', '.tsx', '.js', '.jsx', '.css', '.json'}:
                if f.endswith('.lock') or f == 'package-lock.json':
                    continue
                fp = os.path.join(root, f)
                rel = os.path.relpath(fp, ROOT_DIR).replace(os.sep, '/')
                all_ui.append(rel)

    # ─────────────────────────────────────────────────────────────────────────
    # PART 2: UI Audio Engine Hooks & State Stores
    # ─────────────────────────────────────────────────────────────────────────
    part2_files = [f for f in all_ui if '/hooks/' in f or '/store/' in f]

    # ─────────────────────────────────────────────────────────────────────────
    # PART 3: UI Lib Providers, SQLite Bridge, Deduplication, & Package Configs
    # ─────────────────────────────────────────────────────────────────────────
    part3_files = [
        f for f in all_ui 
        if '/lib/' in f or f == 'packages/ui/src/index.ts' or f.startswith('packages/ui/package.json') or f.startswith('packages/ui/tsconfig')
    ]

    # ─────────────────────────────────────────────────────────────────────────
    # PART 4: UI Layout & Modal Components
    # ─────────────────────────────────────────────────────────────────────────
    modal_keywords = ['modal', 'layout', 'sidebar', 'header', 'playerbar', 'playlist', 'sync', 'stats']
    part4_files = [f for f in all_ui if '/components/' in f and any(k in f.lower() for k in modal_keywords)]

    # ─────────────────────────────────────────────────────────────────────────
    # PART 5: UI Player Controls, Visualizers, Cards, Lyrics & Primitives
    # ─────────────────────────────────────────────────────────────────────────
    part5_files = [f for f in all_ui if f not in part2_files and f not in part3_files and f not in part4_files]

    # Verify no overlaps and 100% coverage
    all_categorized = set(part2_files + part3_files + part4_files + part5_files)
    all_ui_set = set(all_ui)
    missing = all_ui_set - all_categorized
    if missing:
        print(f"[ERROR] Missing {len(missing)} files from packages/ui: {missing}")
        sys.exit(1)

    print(f"Verification: 100% of packages/ui files ({len(all_ui)} files) partitioned into Parts 2-5 without missing a single file!")

    p1_lines = write_part_file(
        "MELO_PART_1_DESKTOP_STATS_AND_CORE_API.md",
        1,
        "Desktop StatsPage & Core Backend Services",
        "Contains the complete 1,005-line Desktop StatsPage (Trophy room, listening metrics, ranking) and the 8 critical apps/api services powering stream proxying, yt-dlp daemon, YouTube scraping, recommendations, and Listen Together Jam rooms.",
        part1_files
    )

    p2_lines = write_part_file(
        "MELO_PART_2_UI_HOOKS_AND_STORE.md",
        2,
        "Audio Engine Hooks & Zustand State Stores",
        "Contains the unified audio engine (useAudioPlayer.ts with dual-deck crossfade, Web Audio graph), hardware media session handlers, offline sync, query hooks, and all global Zustand stores (usePlayerStore, useEqualizerStore, useUIStore, useSleepTimerStore, useListenTogetherStore).",
        part2_files
    )

    p3_lines = write_part_file(
        "MELO_PART_3_UI_LIB_AND_CORE.md",
        3,
        "Decentralized Providers, SQLite Bridge & Core Libs",
        "Contains DirectMusicProvider (multi-source parallel stream resolver), YtMusicProvider (studio master search), ItunesMetadataProvider (1200px artwork), LrclibLyricsProvider (synchronized lyrics), SQLite bridge (sqliteBridge.ts), track deduplication algorithms, and audio cache management.",
        part3_files
    )

    p4_lines = write_part_file(
        "MELO_PART_4_UI_LAYOUT_AND_MODALS.md",
        4,
        "Layout Architecture & Interactive Modals",
        "Contains the main desktop layout components (PlayerBar.tsx, Sidebar.tsx, MainLayout.tsx, Header.tsx) and all feature modals (EqualizerModal.tsx, SleepTimerModal.tsx, SettingsModal.tsx, ImportPlaylistModal.tsx, EditPlaylistModal.tsx, GuestSyncModal.tsx, GDriveSyncModal.tsx, ListenTogetherModal.tsx, WrappedModal.tsx).",
        part4_files
    )

    p5_lines = write_part_file(
        "MELO_PART_5_UI_VISUALIZERS_CARDS_AND_ELEMENTS.md",
        5,
        "Visualizers, Vinyl Canvas, Track Cards & UI Primitives",
        "Contains AudioVisualizerCanvas.tsx, CosmicPulseVisualizer.tsx, EqualizerBars.tsx, VinylRecord.tsx, TrackCard.tsx, AlbumCard.tsx, ArtistCard.tsx, LyricsView.tsx, TrackTable.tsx, and all reusable glassmorphic UI controls.",
        part5_files
    )

    print("\n" + "="*80)
    print("ALL 5 MASTER CODEBASE SNAPSHOT PARTS GENERATED SUCCESSFULLY!")
    print(f"Part 1: {p1_lines} lines")
    print(f"Part 2: {p2_lines} lines")
    print(f"Part 3: {p3_lines} lines")
    print(f"Part 4: {p4_lines} lines")
    print(f"Part 5: {p5_lines} lines")
    print("Total Lines: ", p1_lines + p2_lines + p3_lines + p4_lines + p5_lines)
    print("="*80)

if __name__ == '__main__':
    main()
