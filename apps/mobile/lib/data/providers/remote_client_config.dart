import 'dart:convert';

/// How the YouTube player uses the local WebView PO token minter.
enum PoTokenMode {
  lazyOn403,
  preferMweb,
  off;

  static PoTokenMode fromWire(String? raw) {
    switch ((raw ?? '').trim().toLowerCase()) {
      case 'prefer_mweb':
        return PoTokenMode.preferMweb;
      case 'off':
        return PoTokenMode.off;
      case 'lazy_on_403':
      default:
        return PoTokenMode.lazyOn403;
    }
  }

  String get wireName => switch (this) {
    PoTokenMode.lazyOn403 => 'lazy_on_403',
    PoTokenMode.preferMweb => 'prefer_mweb',
    PoTokenMode.off => 'off',
  };
}

/// Backward-compatible remote client configuration.
///
/// Existing JSON payloads without PO token fields keep the historical client
/// order. Only the optional `poTokenMode` and `clientPriority` keys are added.
class RemoteClientConfig {
  const RemoteClientConfig({
    this.poTokenMode = PoTokenMode.lazyOn403,
    this.clientPriority = defaultClientPriority,
  });

  static const List<String> defaultClientPriority = <String>[
    'VISIONOS',
    'IOS',
    'TVHTML5_SIMPLY_EMBEDDED_PLAYER',
    'ANDROID_VR',
    'ANDROID_MUSIC',
  ];

  static const RemoteClientConfig defaults = RemoteClientConfig();

  final PoTokenMode poTokenMode;
  final List<String> clientPriority;

  /// Parses a JSON string or map. Unknown keys and unsupported client names are
  /// ignored so older and newer config payloads stay compatible.
  static RemoteClientConfig parse(Object? raw) {
    if (raw == null) return defaults;
    Map<String, dynamic> map;
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return defaults;
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is! Map) return defaults;
        map = decoded.cast<String, dynamic>();
      } catch (_) {
        return defaults;
      }
    } else if (raw is Map) {
      map = raw.cast<String, dynamic>();
    } else {
      return defaults;
    }

    final mode = PoTokenMode.fromWire(
      (map['poTokenMode'] ?? map['po_token_mode'])?.toString(),
    );
    final rawPriority = map['clientPriority'] ?? map['client_priority'];
    final priority = <String>[];
    if (rawPriority is List) {
      for (final item in rawPriority) {
        final normalized = _canonicalClientName(item.toString());
        if (normalized != null && !priority.contains(normalized)) {
          priority.add(normalized);
        }
      }
    }
    if (priority.isEmpty) {
      priority.addAll(defaultClientPriority);
    }
    return RemoteClientConfig(
      poTokenMode: mode,
      clientPriority: List<String>.unmodifiable(priority),
    );
  }

  /// Maps friendly remote-config names to InnerTube client names.
  static String? _canonicalClientName(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'mweb':
        return 'MWEB';
      case 'web_safari':
      case 'websafari':
        return 'WEB_SAFARI';
      case 'tv_samsung':
      case 'tvsamsung':
        return 'TVHTML5_SIMPLY_EMBEDDED_PLAYER';
      case 'android_vr':
        return 'ANDROID_VR';
      case 'web_embedded':
        return 'WEB_EMBEDDED_PLAYER';
      case 'visionos':
        return 'VISIONOS';
      case 'ios':
        return 'IOS';
      case 'android_music':
        return 'ANDROID_MUSIC';
      case 'tvhtml5_simply_embedded_player':
        return 'TVHTML5_SIMPLY_EMBEDDED_PLAYER';
      case 'web':
      case 'web_remix':
      case 'web_music':
        return 'WEB_REMIX';
      default:
        return null;
    }
  }
}
