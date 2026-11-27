<div align="center">

# MELØ

**Listen Differently.**

A clean, modern desktop music player — **100% free**, with **zero ads**, **zero logins**, and **zero subscriptions**.

[![Latest Release](https://img.shields.io/github/v/release/vedchatvani07/music-player?style=for-the-badge&label=Download&color=1DB954)](https://github.com/vedchatvani07/music-player/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011-0078D6?style=for-the-badge)](https://github.com/vedchatvani07/music-player/releases/latest)

</div>

---

## Download & Install (Windows)

1. Head to the [**Latest Release**](https://github.com/vedchatvani07/music-player/releases/latest) page.
2. Download **`MELO_setup.exe`** from the **Assets** section.
3. Double-click the installer to set up MELØ.

> **Note:** Because MELØ is an independent open-source app, Windows Defender SmartScreen may appear on first launch. Click **More info** → **Run anyway** to continue.

---

## Highlights

- **Stream & Offline Listening:** Play millions of tracks instantly, download favorites for offline playback, or listen to your own local music files.
- **Live Radio:** Explore live radio stations across moods, genres, and countries right from the **Radio** tab.
- **Seamless Transitions:** Built-in crossfade keeps your playlists flowing smoothly from one song to the next.
- **Smart Library & Stats:** Organize playlists, pin favorites, rediscover forgotten tracks, and view your listening history in **Stats & Wrapped**.
- **Listen Together:** Share sessions and listen along with friends in real time.
- **Fast & Minimal:** Native desktop performance with a clean, distraction-free interface.

---

## Keyboard Shortcuts

| Key | Action |
| :--- | :--- |
| `Space` | Play / Pause |
| `Arrow Up` / `Arrow Down` | Navigate search suggestions |
| `Enter` | Select / Play highlighted result |
| `Esc` | Close active popup or search |

---

<details>
<summary><strong>For Developers — Tech Stack & Local Setup</strong></summary>

### Tech Stack
- **Desktop Shell & Backend:** Tauri (Rust)
- **Frontend:** React, TypeScript, Vite, Tailwind CSS

### Running Locally
```bash
# 1. Install dependencies
npm install

# 2. Start the desktop app in development mode
npm run tauri dev --prefix apps/desktop
