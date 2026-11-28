# Privacy Policy for MELØ Music Player

**Last Updated:** September 2026

MELØ ("we", "our", or "the Application") is an open personal audio player designed with user privacy as a primary principle. We do not monetize, sell, or harvest your personal information.

---

## 1. Google OAuth & Google Drive Permissions

MELØ offers an optional cloud backup and sync feature powered by Google Drive. When connecting your Google account:

- **Isolated App Data (`drive.appdata`):** The Application requests access solely to its private Application Data folder in Google Drive. MELØ **cannot** read, view, or alter any personal files, documents, or photos in your Google Drive.
- **Basic Profile Info (`email`, `profile`):** Used strictly to identify your sync session and display your avatar/email in your local settings.
- **Data Stored:** Only your encrypted playlist metadata, favorites, and playback settings are synchronized. No listening metrics are transmitted to any third-party server.

---

## 2. Local Storage

The Application stores cached audio segments, artwork thumbnails, and local databases (SQLite / IndexedDB) locally on your device. You can clear this cache at any time in the app settings.

---

## 3. Third-Party Audio Streams

Audio streams are fetched directly from public sources (JioSaavn, YouTube, SoundCloud, Internet Archive) or processed through your local proxy daemon.

---

## 4. Revoking Permissions

You can disconnect Google Drive sync at any time inside MELØ Settings or by revoking access at [https://myaccount.google.com/permissions](https://myaccount.google.com/permissions).
