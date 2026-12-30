import 'package:audio_service/audio_service.dart';

import '../core/theme/oled_tokens.dart';

/// Shared AudioService configuration used by `main.dart` and unit tests.
///
/// `androidStopForegroundOnPause` must stay `true` so `audio_service` releases
/// the foreground service and its `PARTIAL_WAKE_LOCK` when paused, allowing
/// Android Doze to save battery.
const AudioServiceConfig meloAudioServiceConfig = AudioServiceConfig(
  androidNotificationChannelId: 'com.melo.mobile.channel.audio',
  androidNotificationChannelName: 'MELØ Playback',
  androidNotificationChannelDescription: 'Music playback controls',
  androidNotificationIcon: 'drawable/ic_stat_melo',
  androidNotificationOngoing: true,
  androidStopForegroundOnPause: true,
  androidNotificationClickStartsActivity: true,
  androidShowNotificationBadge: false,
  notificationColor: OledTokens.oledBlack,
);
