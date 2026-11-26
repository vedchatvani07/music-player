import { 
  sqliteExportDatabase, 
  sqliteImportDatabase, 
  sqliteGetSetting, 
  sqliteSetSetting,
  sqliteExportSyncData,
  sqliteMergeSyncData,
  MergeStats,
  SyncPayload
} from './sqliteBridge';

const GDRIVE_DELTA_FILE_NAME = 'melo_sync_data.json';
const GDRIVE_FILE_NAME = 'melo_database.sqlite';
const GDRIVE_TOKEN_KEY = 'melo_gdrive_access_token';
const GDRIVE_REFRESH_TOKEN_KEY = 'melo_gdrive_refresh_token';
const GDRIVE_CLIENT_ID_KEY = 'melo_gdrive_client_id';
const GDRIVE_CLIENT_SECRET_KEY = 'melo_gdrive_client_secret';
const GDRIVE_LAST_SYNC_KEY = 'melo_gdrive_last_synced';

const DEFAULT_CLIENT_ID =
  (typeof process !== 'undefined' ? process.env?.GOOGLE_CLIENT_ID : null) ||
  (import.meta as any)?.env?.VITE_GOOGLE_CLIENT_ID ||
  '';
const DEFAULT_CLIENT_SECRET =
  (typeof process !== 'undefined' ? process.env?.GOOGLE_CLIENT_SECRET : null) ||
  (import.meta as any)?.env?.VITE_GOOGLE_CLIENT_SECRET ||
  '';

export interface GDriveSyncStatus {
  isSignedIn: boolean;
  lastSyncedAt: number | null;
  isSyncing: boolean;
  error: string | null;
}

/**
 * Safely opens an external URL using the system's default browser (Chrome, Edge, etc.)
 */
export async function openBrowserUrl(url: string): Promise<void> {
  if (typeof window === 'undefined') return;
  const w = window as any;
  if (w.__TAURI_INTERNALS__ || w.__TAURI__) {
    try {
      const { openUrl } = await import('@tauri-apps/plugin-opener');
      await openUrl(url);
      return;
    } catch (e) {
      console.warn('Failed to open URL with @tauri-apps/plugin-opener:', e);
    }
  }
  window.open(url, '_blank', 'noopener,noreferrer');
}

/**
 * Google Drive "Bring Your Own Cloud" Sync Engine
 * Syncs the local database.sqlite directly to the user's personal Google Drive AppData folder.
 */
export class GDriveSyncEngine {

  /**
   * Retrieves the active Google OAuth Client ID
   */
  public static async getClientId(): Promise<string> {
    const fromSqlite = await sqliteGetSetting(GDRIVE_CLIENT_ID_KEY);
    if (fromSqlite && fromSqlite.trim()) return fromSqlite.trim();
    if (typeof window !== 'undefined') {
      const ls = localStorage.getItem(GDRIVE_CLIENT_ID_KEY);
      if (ls && ls.trim()) return ls.trim();
    }
    const envId = (typeof process !== 'undefined' ? process.env?.GOOGLE_CLIENT_ID : null) || (import.meta as any)?.env?.VITE_GOOGLE_CLIENT_ID;
    return envId || DEFAULT_CLIENT_ID;
  }

  /**
   * Saves custom Client ID
   */
  public static async setClientId(clientId: string): Promise<void> {
    await sqliteSetSetting(GDRIVE_CLIENT_ID_KEY, clientId);
    if (typeof window !== 'undefined') {
      localStorage.setItem(GDRIVE_CLIENT_ID_KEY, clientId);
    }
  }

  /**
   * Retrieves the active Google OAuth Client Secret
   */
  public static async getClientSecret(): Promise<string> {
    const fromSqlite = await sqliteGetSetting(GDRIVE_CLIENT_SECRET_KEY);
    if (fromSqlite && fromSqlite.trim()) return fromSqlite.trim();
    if (typeof window !== 'undefined') {
      const ls = localStorage.getItem(GDRIVE_CLIENT_SECRET_KEY);
      if (ls && ls.trim()) return ls.trim();
    }
    const envSecret = (typeof process !== 'undefined' ? process.env?.GOOGLE_CLIENT_SECRET : null) || (import.meta as any)?.env?.VITE_GOOGLE_CLIENT_SECRET;
    return envSecret || DEFAULT_CLIENT_SECRET;
  }

  /**
   * Saves custom Client Secret
   */
  public static async setClientSecret(secret: string): Promise<void> {
    await sqliteSetSetting(GDRIVE_CLIENT_SECRET_KEY, secret);
    if (typeof window !== 'undefined') {
      localStorage.setItem(GDRIVE_CLIENT_SECRET_KEY, secret);
    }
  }

  /**
   * Generates the Google OAuth authorization URL
   */
  public static async getAuthUrl(): Promise<string> {
    const clientId = await this.getClientId();
    const scope = encodeURIComponent('https://www.googleapis.com/auth/drive.appdata email profile');
    const redirectUri = encodeURIComponent('http://localhost');
    return `https://accounts.google.com/o/oauth2/v2/auth?client_id=${encodeURIComponent(clientId)}&redirect_uri=${redirectUri}&response_type=code&scope=${scope}&access_type=offline&prompt=consent`;
  }

  /**
   * Extracts the raw authorization code from whatever the user pastes:
   * - Full URL: http://localhost/?code=4/0AX...
   * - Address bar snippet: localhost/?code=4/0AX...
   * - Direct code: 4/0AX...
   */
  public static extractCodeFromInput(input: string): string {
    const raw = input.trim();
    if (!raw) return '';

    // If already access token
    if (raw.startsWith('ya29.')) return raw;

    // If pasted full URL or contains ?code= or &code=
    if (raw.includes('code=')) {
      try {
        const urlStr = raw.startsWith('http://') || raw.startsWith('https://') ? raw : `http://${raw}`;
        const urlObj = new URL(urlStr);
        const code = urlObj.searchParams.get('code');
        if (code) return decodeURIComponent(code);
      } catch {}

      const match = raw.match(/[?&]code=([^&]+)/);
      if (match) {
        return decodeURIComponent(match[1]);
      }
    }

    return decodeURIComponent(raw);
  }

  /**
   * Exchanges an authorization code for an OAuth access token and refresh token
   */
  public static async exchangeAuthCode(authCode: string): Promise<{ success: boolean; error?: string }> {
    const clientId = await this.getClientId();
    const clientSecret = await this.getClientSecret();

    try {
      const cleanCode = this.extractCodeFromInput(authCode);
      const body = new URLSearchParams({
        code: cleanCode,
        client_id: clientId,
        client_secret: clientSecret,
        redirect_uri: 'http://localhost',
        grant_type: 'authorization_code',
      });


      const res = await fetch('https://oauth2.googleapis.com/token', {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: body.toString(),
      });

      const json = await res.json();
      if (!res.ok || json.error) {
        return { success: false, error: json.error_description || json.error || 'Token exchange failed' };
      }

      if (json.access_token) {
        await this.setToken(json.access_token);
        if (json.refresh_token) {
          await sqliteSetSetting(GDRIVE_REFRESH_TOKEN_KEY, json.refresh_token);
          if (typeof window !== 'undefined') {
            localStorage.setItem(GDRIVE_REFRESH_TOKEN_KEY, json.refresh_token);
          }
        }
        return { success: true };
      }

      return { success: false, error: 'No access token received in Google response' };
    } catch (err: any) {
      return { success: false, error: err.message || 'Token request failed' };
    }
  }

  /**
   * Fetches Google user profile using an OAuth access token
   */
  public static async fetchGoogleProfile(accessToken: string): Promise<{ id: string; email: string; name: string; picture?: string } | null> {
    try {
      const res = await fetch('https://www.googleapis.com/oauth2/v2/userinfo', {
        headers: { Authorization: `Bearer ${accessToken}` },
      });
      if (res.ok) {
        return await res.json();
      }
    } catch (e) {
      console.warn('Failed to fetch Google profile:', e);
    }
    return null;
  }

  /**
   * Performs complete sign-in using Google auth code or access token
   */
  public static async loginWithGoogleCode(codeOrToken: string): Promise<{ success: boolean; user?: any; token?: string; error?: string }> {
    let token = codeOrToken.trim();
    if (!token.startsWith('ya29.')) {
      const exchangeRes = await this.exchangeAuthCode(token);
      if (!exchangeRes.success) {
        return { success: false, error: exchangeRes.error };
      }
      token = (await this.getToken()) || '';
    } else {
      await this.setToken(token);
    }

    if (!token) return { success: false, error: 'Could not resolve Google access token' };

    const profile = await this.fetchGoogleProfile(token);
    
    // Check if there is an existing custom username in SQLite or localStorage
    let savedUsername = await sqliteGetSetting('melo_username');
    if (!savedUsername && typeof window !== 'undefined') {
      savedUsername = localStorage.getItem('melo_username');
    }
    const defaultUsername = savedUsername || profile?.email?.split('@')[0] || profile?.name?.toLowerCase().replace(/\s+/g, '_') || 'listener';

    if (!savedUsername) {
      await sqliteSetSetting('melo_username', defaultUsername);
      if (typeof window !== 'undefined') {
        localStorage.setItem('melo_username', defaultUsername);
      }
    }

    const user = {
      id: profile?.id || 'google-user',
      name: defaultUsername,
      username: defaultUsername,
      email: profile?.email || 'user@google.com',
      avatarUrl: profile?.picture,
      hasCompletedOnboarding: true,
    };

    return {
      success: true,
      token,
      user,
    };
  }


  /**
   * Retrieves the stored Google OAuth token
   */
  public static async getToken(): Promise<string | null> {
    const fromSqlite = await sqliteGetSetting(GDRIVE_TOKEN_KEY);
    if (fromSqlite) return fromSqlite;
    if (typeof window !== 'undefined') {
      return localStorage.getItem(GDRIVE_TOKEN_KEY);
    }
    return null;
  }

  /**
   * Saves the user's Google OAuth token
   */
  public static async setToken(token: string): Promise<void> {
    await sqliteSetSetting(GDRIVE_TOKEN_KEY, token);
    if (typeof window !== 'undefined') {
      localStorage.setItem(GDRIVE_TOKEN_KEY, token);
    }
  }

  /**
   * Clears the user's Google OAuth token (sign out)
   */
  public static async clearToken(): Promise<void> {
    await sqliteSetSetting(GDRIVE_TOKEN_KEY, '');
    await sqliteSetSetting(GDRIVE_REFRESH_TOKEN_KEY, '');
    if (typeof window !== 'undefined') {
      localStorage.removeItem(GDRIVE_TOKEN_KEY);
      localStorage.removeItem(GDRIVE_REFRESH_TOKEN_KEY);
    }
  }

  /**
   * Gets the last sync timestamp
   */
  public static async getLastSync(): Promise<number | null> {
    const raw = await sqliteGetSetting(GDRIVE_LAST_SYNC_KEY);
    if (raw) return parseInt(raw, 10);
    if (typeof window !== 'undefined') {
      const ls = localStorage.getItem(GDRIVE_LAST_SYNC_KEY);
      if (ls) return parseInt(ls, 10);
    }
    return null;
  }

  /**
   * Uploads database.sqlite to Google Drive's hidden AppData folder
   */
  /**
   * Helper to upload or update a file in Google Drive AppData folder
   */
  public static async uploadOrUpdateFile(
    token: string,
    fileName: string,
    contentType: string,
    blob: Blob
  ): Promise<{ success: boolean; fileId?: string; error?: string }> {
    try {
      const searchRes = await fetch(
        `https://www.googleapis.com/drive/v3/files?spaces=appDataFolder&q=name='${encodeURIComponent(fileName)}'`,
        { headers: { Authorization: `Bearer ${token}` } }
      );

      if (!searchRes.ok) {
        return { success: false, error: `Google API Error: ${searchRes.statusText}` };
      }

      const searchJson = await searchRes.json();
      const existingFile = searchJson.files?.[0];

      if (existingFile?.id) {
        const updateRes = await fetch(
          `https://www.googleapis.com/upload/drive/v3/files/${existingFile.id}?uploadType=media`,
          {
            method: 'PATCH',
            headers: {
              Authorization: `Bearer ${token}`,
              'Content-Type': contentType,
            },
            body: blob,
          }
        );
        if (!updateRes.ok) return { success: false, error: `Failed to update ${fileName} on Google Drive` };
        return { success: true, fileId: existingFile.id };
      } else {
        const metadata = {
          name: fileName,
          parents: ['appDataFolder'],
        };
        const form = new FormData();
        form.append('metadata', new Blob([JSON.stringify(metadata)], { type: 'application/json' }));
        form.append('file', blob);

        const createRes = await fetch(
          'https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart',
          {
            method: 'POST',
            headers: { Authorization: `Bearer ${token}` },
            body: form,
          }
        );
        if (!createRes.ok) return { success: false, error: `Failed to create ${fileName} on Google Drive` };
        const createJson = await createRes.json();
        return { success: true, fileId: createJson.id };
      }
    } catch (e: any) {
      return { success: false, error: e.message || 'File upload failed' };
    }
  }

  /**
   * Two-Way Conflict-Free Multi-Device Sync:
   * 1. Downloads remote delta changes from Google Drive AppData (melo_sync_data.json)
   * 2. Merges remote playlists, tracks, favorites, and history into local SQLite using row timestamps (LWW)
   * 3. Exports unified local state and updates Google Drive (melo_sync_data.json & melo_database.sqlite)
   * Prevents overwrites, preserves concurrent offline edits from multiple devices with zero data loss.
   */
  public static async uploadToDrive(): Promise<{ success: boolean; mergeStats?: MergeStats; error?: string }> {
    const token = await this.getToken();
    if (!token) return { success: false, error: 'Google Drive account not connected' };

    try {
      let mergeStats: MergeStats | undefined;

      // ── Step 1: Check for existing cloud delta to merge changes from other devices ──
      const searchRes = await fetch(
        `https://www.googleapis.com/drive/v3/files?spaces=appDataFolder&q=name='${GDRIVE_DELTA_FILE_NAME}'`,
        { headers: { Authorization: `Bearer ${token}` } }
      );

      if (searchRes.ok) {
        const searchJson = await searchRes.json();
        const existingDeltaFile = searchJson.files?.[0];

        if (existingDeltaFile?.id) {
          const deltaRes = await fetch(
            `https://www.googleapis.com/drive/v3/files/${existingDeltaFile.id}?alt=media`,
            { headers: { Authorization: `Bearer ${token}` } }
          );

          if (deltaRes.ok) {
            try {
              const remotePayload: SyncPayload = await deltaRes.json();
              if (remotePayload && Array.isArray(remotePayload.playlists)) {
                // Merge remote device changes into local database atomically
                mergeStats = await sqliteMergeSyncData(remotePayload);
                console.log('[SYNC] Remote delta merged:', mergeStats);
              }
            } catch (err) {
              console.warn('[SYNC] Failed to parse or merge remote delta JSON:', err);
            }
          }
        }
      }

      // ── Step 2: Export unified state containing both local and merged remote records ──
      const unifiedPayload = await sqliteExportSyncData(0);
      const jsonStr = JSON.stringify(unifiedPayload);
      const jsonBlob = new Blob([jsonStr], { type: 'application/json' });

      // Upload unified delta JSON
      const deltaUploadRes = await this.uploadOrUpdateFile(
        token,
        GDRIVE_DELTA_FILE_NAME,
        'application/json',
        jsonBlob
      );
      if (!deltaUploadRes.success) {
        return { success: false, error: deltaUploadRes.error };
      }

      // ── Step 3: Also update database.sqlite binary snapshot for raw backup convenience ──
      try {
        const dataBytes = await sqliteExportDatabase();
        if (dataBytes && dataBytes.length > 0) {
          const sqliteBlob = new Blob([new Uint8Array(dataBytes)], { type: 'application/x-sqlite3' });
          await this.uploadOrUpdateFile(
            token,
            GDRIVE_FILE_NAME,
            'application/x-sqlite3',
            sqliteBlob
          );
        }
      } catch (e) {
        console.debug('[SYNC] Binary sqlite export skipped (non-tauri or busy):', e);
      }

      const now = Date.now();
      await sqliteSetSetting(GDRIVE_LAST_SYNC_KEY, now.toString());
      if (typeof window !== 'undefined') {
        localStorage.setItem(GDRIVE_LAST_SYNC_KEY, now.toString());
      }

      return { success: true, mergeStats };
    } catch (e: any) {
      return { success: false, error: e.message || 'Unknown sync error' };
    }
  }

  /**
   * Downloads and merges cloud changes from Google Drive AppData folder
   */
  public static async downloadFromDrive(): Promise<{ success: boolean; mergeStats?: MergeStats; error?: string }> {
    const token = await this.getToken();
    if (!token) return { success: false, error: 'Google Drive account not connected' };

    try {
      // 1. Try to download and merge delta JSON first (conflict-free)
      const searchDelta = await fetch(
        `https://www.googleapis.com/drive/v3/files?spaces=appDataFolder&q=name='${GDRIVE_DELTA_FILE_NAME}'`,
        { headers: { Authorization: `Bearer ${token}` } }
      );

      if (searchDelta.ok) {
        const searchJson = await searchDelta.json();
        const deltaFile = searchJson.files?.[0];

        if (deltaFile?.id) {
          const deltaRes = await fetch(
            `https://www.googleapis.com/drive/v3/files/${deltaFile.id}?alt=media`,
            { headers: { Authorization: `Bearer ${token}` } }
          );

          if (deltaRes.ok) {
            const remotePayload: SyncPayload = await deltaRes.json();
            const mergeStats = await sqliteMergeSyncData(remotePayload);

            const now = Date.now();
            await sqliteSetSetting(GDRIVE_LAST_SYNC_KEY, now.toString());
            if (typeof window !== 'undefined') {
              localStorage.setItem(GDRIVE_LAST_SYNC_KEY, now.toString());
            }

            return { success: true, mergeStats };
          }
        }
      }

      // 2. Fallback: If no delta JSON exists, restore full database.sqlite binary
      const searchRes = await fetch(
        `https://www.googleapis.com/drive/v3/files?spaces=appDataFolder&q=name='${GDRIVE_FILE_NAME}'`,
        { headers: { Authorization: `Bearer ${token}` } }
      );

      if (!searchRes.ok) {
        return { success: false, error: `Google API Error: ${searchRes.statusText}` };
      }

      const searchJson = await searchRes.json();
      const existingFile = searchJson.files?.[0];
      if (!existingFile?.id) {
        return { success: false, error: 'No existing MELØ backup found in your Google Drive' };
      }

      const fileRes = await fetch(
        `https://www.googleapis.com/drive/v3/files/${existingFile.id}?alt=media`,
        { headers: { Authorization: `Bearer ${token}` } }
      );

      if (!fileRes.ok) {
        return { success: false, error: 'Failed to download backup file from Google Drive' };
      }

      const arrayBuffer = await fileRes.arrayBuffer();
      const data = Array.from(new Uint8Array(arrayBuffer));
      await sqliteImportDatabase(data);

      const now = Date.now();
      await sqliteSetSetting(GDRIVE_LAST_SYNC_KEY, now.toString());
      if (typeof window !== 'undefined') {
        localStorage.setItem(GDRIVE_LAST_SYNC_KEY, now.toString());
      }

      return { success: true };
    } catch (e: any) {
      return { success: false, error: e.message || 'Unknown restore error' };
    }
  }

  /**
   * Triggers a browser/webview file download of the raw SQLite database for offline backup
   */
  public static async exportLocalFile(): Promise<void> {
    const dataBytes = await sqliteExportDatabase();
    const blob = new Blob([new Uint8Array(dataBytes)], { type: 'application/x-sqlite3' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `melo_backup_${new Date().toISOString().slice(0, 10)}.sqlite`;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    URL.revokeObjectURL(url);
  }

  /**
   * Imports a local .sqlite file into the app's database
   */
  public static async importLocalFile(file: File): Promise<boolean> {
    const arrayBuffer = await file.arrayBuffer();
    const data = Array.from(new Uint8Array(arrayBuffer));
    return sqliteImportDatabase(data);
  }
}

let syncTimeout: ReturnType<typeof setTimeout> | null = null;

/**
 * Schedules a background sync to Google Drive, debouncing multiple rapid calls.
 */
export function scheduleDriveSync(): void {
  if (syncTimeout) {
    clearTimeout(syncTimeout);
  }
  syncTimeout = setTimeout(async () => {
    syncTimeout = null;
    const token = await GDriveSyncEngine.getToken();
    if (token) {
      console.log('Auto-syncing SQLite database to Google Drive...');
      GDriveSyncEngine.uploadToDrive().catch(e => console.error('Auto-sync failed:', e));
    }
  }, 10000); // Wait 10 seconds after the last database change
}
