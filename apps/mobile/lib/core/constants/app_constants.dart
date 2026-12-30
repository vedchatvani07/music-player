/// Core runtime limits, timeouts, and consumer-friendly copy for MELØ Mobile.
abstract final class AppConstants {
  static const String appName = 'MELØ';
  static const String databaseFileName = 'melo.sqlite';

  // Network Timeouts
  static const Duration losslessAddonTimeout = Duration(milliseconds: 3000);
  static const Duration losslessAddonCallTimeout = Duration(seconds: 45);
  static const Duration sponsorBlockTimeout = Duration(milliseconds: 3000);
  static const Duration defaultNetworkTimeout = Duration(seconds: 12);

  // Two-Tier Storage & Downloads
  static const int bytesPerMb = 1024 * 1024;
  static const int defaultStreamCacheMaxBytes = 200 * bytesPerMb;
  static const List<int> streamCacheCapOptionsMb = [0, 100, 200, 500];
  static const int minFreeSpaceForDownloadBytes = 200 * bytesPerMb;
  static const int maxConcurrentDownloads = 2;

  // Directory Subpaths
  static const String streamCacheDirName = 'stream_cache';
  static const String downloadsDirName = 'downloads';
  static const String downloadsAudioSubdir = 'audio';
  static const String downloadsArtworkSubdir = 'artwork';
  static const String downloadsLyricsSubdir = 'lyrics';
  static const String meloVaultDirName = 'melo_vault';
  static const String localCoversDirName = 'local_covers';

  // Smart Virtual Playlist IDs
  static const String smartPlaylistLikedId = '__smart_liked_songs__';
  static const String smartPlaylistMostPlayedId = '__smart_most_played__';
  static const String smartPlaylistRecentlyAddedId = '__smart_recently_added__';

  // Prefetch & Recovery
  static const double prefetchProgressThreshold = 0.20;
  static const Duration prefetchElapsedThreshold = Duration(seconds: 15);
  static const int maxPlaybackRecoveryRetries = 2;

  // Local Audio Scanner Filtering
  static const int minLocalAudioDurationMs = 15000;
  static const List<String> supportedLocalExtensions = [
    '.mp3',
    '.flac',
    '.m4a',
    '.opus',
    '.ogg',
    '.wav',
  ];
  static const List<String> ignoredLocalDirectories = [
    '/Android/data',
    '/Ringtones',
    '/Notifications',
    '/Alarms',
  ];

  // Caching TTLs
  static const Duration sponsorBlockCacheTtl = Duration(days: 14);
  static const Duration topPicksCacheTtl = Duration(hours: 4);

  // Telemetry Smoothing
  static const double telemetrySmoothLerp = 0.13;

  // Settings Keys in AppSettings table
  static const String settingWifiQuality = 'wifi_quality';
  static const String settingCellularQuality = 'cellular_quality';
  static const String settingDownloadQuality = 'download_quality';
  static const String settingStreamCacheMaxMb = 'stream_cache_max_mb';
  static const String settingLosslessAddonUrl = 'lossless_addon_url';
  static const String settingExternalAddonUrl = 'external_addon_url';
  static const String defaultExternalAddonUrl = String.fromEnvironment(
    'MELO_DEFAULT_ADDON_URL',
    defaultValue: 'https://lossless-extension-azure-mu.vercel.app',
  );
  static const String settingSponsorBlockEnabled = 'sponsorblock_enabled';
  static const String settingEncryptDownloads = 'encrypt_downloads';
  static const String settingDownloadedOnly = 'downloaded_only_mode';
  static const String settingPreferredAudioSource = 'preferred_audio_source';
  static const String settingHasCompletedOnboarding = 'has_completed_onboarding';
  static const String settingAppFont = 'app_font';
  static const String settingLyricStyleMode = 'lyric_style_mode';
  static const String settingFixedLyricStyle = 'fixed_lyric_style';
  static const String settingContextualEmojisEnabled = 'contextual_emojis_enabled';
  static const String settingAutoLandscapeCinema = 'auto_landscape_cinema';
  static const String settingCinemaShowClock = 'cinema_show_clock';
  static const String settingNowPlayingArtworkMode = 'now_playing_artwork_mode';
  static const String settingNowPlayingBackdropMode =
      'now_playing_backdrop_mode';
  static const String settingCinemaBackdropMode = 'cinema_backdrop_mode';
  static const String settingTransitionMode = 'transition_mode';
  static const String settingTimedCrossfadeSeconds = 'timed_crossfade_seconds';
  static const String settingSolsticeOnlineDataPolicy =
      'solstice_online_data_policy';
  static const String settingEqEnabled = 'eq_enabled';
  static const String settingEqPreset = 'eq_preset';
  static const String settingEqBands = 'eq_bands';
  static const String settingLoudnessEnhancerEnabled = 'loudness_enhancer_enabled';
  static const String settingPlaybackSpeed = 'playback_speed';
  static const String settingAutoplayRadioEnabled = 'autoplay_radio_enabled';
  static const String settingUsername = 'melo_username';
  static const String settingRemoteClientConfig = 'remote_client_config';
  static const String settingAudioCacheMaxMb = settingStreamCacheMaxMb;

  // Strictly Consumer-Friendly Copy (Zero Technical Jargon)
  static const String copySettings = 'Settings';
  static const String copyLibrary = 'Library';
  static const String copyDownloadedOnly = 'Downloaded Only';
  static const String copyLikedSongs = 'Liked Songs';
  static const String copyMostPlayed = 'Most Played';
  static const String copyRecentlyAdded = 'Recently Added';
  static const String copyPlaylists = 'Playlists';
  static const String copyOfflineVault = 'Downloads & Storage';
  static const String copyEncryptOfflineDownloads = 'Encrypt Offline Downloads';
  static const String copyDownloadAll = 'Download All';
  static const String copyExportOfflineBackup = 'Export Offline Backup';
  static const String copyRestoreOfflineBackup = 'Restore Offline Backup';
  static const String copyClearOfflineCache = 'Clear Offline Cache';
  static const String copyExternalAudioSource = 'External Audio Source';
  static const String copyStatusConnected = 'Connected';
  static const String copyStatusUnavailable = 'Unavailable';
  static const String copyStatusOff = 'Off';
  static const String copyStreamCache = 'Stream Cache';
  static const String copyDownloads = 'Downloads';
  static const String copyPlaybackUnavailable = "Couldn't play this track right now";
  static const String copyPlaybackInterrupted =
      'Playback interrupted — tap Retry to reconnect';
  static const String copyWeakConnection = 'Weak connection — tap Retry';
  static const String copyRetry = 'Retry';
  static const String copyDownloadUnavailable =
      "Couldn't download this track right now";
  static const String copySponsorBlockSkipped = 'Skipped non-music section';
  static const String copyUndo = 'Undo';
  static const String copyLocalMusic = 'Local Music';
  static const String copyScanLocalMusic = 'Scan device for audio';
  static const String copyLowStorageNotice =
      'Not enough storage space available for offline downloads';
  static const String copyOfflineLibraryNotice = 'Searching offline library';
  static const String copyPlaylistImported = 'Playlist added to your library';
  static const String copyCacheCleared = 'Stream cache cleared';
}
