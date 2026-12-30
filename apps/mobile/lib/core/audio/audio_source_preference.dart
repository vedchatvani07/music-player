/// User-selectable live audio playback source priority for MELØ Mobile.
enum AudioSourcePreference {
  auto('auto', 'Auto', 'Automatically picks the fastest reliable stream'),
  youtubeMusic('youtube', 'YouTube Music', 'Clean audio via YouTube Music'),
  jiosaavn('jiosaavn', 'JioSaavn', 'High-clarity catalog via JioSaavn'),
  custom('addon', 'Custom Source', 'Your configured external audio source');

  const AudioSourcePreference(this.storageId, this.label, this.description);

  final String storageId;
  final String label;
  final String description;

  static AudioSourcePreference fromStorage(String? raw) {
    final clean = raw?.trim().toLowerCase() ?? '';
    return switch (clean) {
      'youtube' || 'youtube_music' || 'youtubemusic' =>
        AudioSourcePreference.youtubeMusic,
      'jiosaavn' => AudioSourcePreference.jiosaavn,
      'addon' || 'lossless_addon' || 'custom' => AudioSourcePreference.custom,
      _ => AudioSourcePreference.auto,
    };
  }

  /// Friendly display badge shown beneath the track title on Now Playing.
  static String sourceDisplayLabel(
    String rawSource, {
    String? resolvedFromTier,
    bool isLocal = false,
  }) {
    if (resolvedFromTier == 'tier2_download' || isLocal) {
      return 'Offline';
    }
    return switch (rawSource.trim().toLowerCase()) {
      'youtube' => 'YouTube Music',
      'jiosaavn' => 'JioSaavn',
      'soundcloud' => 'SoundCloud',
      'bandcamp' => 'Bandcamp',
      'addon' || 'lossless_addon' => 'Custom',
      'opensubsonic' => 'OpenSubsonic',
      'local' => 'Offline',
      _ => 'Auto',
    };
  }
}
