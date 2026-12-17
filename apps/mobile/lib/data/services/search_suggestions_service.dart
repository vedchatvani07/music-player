import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../audio/audio_providers.dart';
import '../db/app_database.dart';

enum SearchSuggestionSource { local, youtubeMusic, webSuggest }

class SearchSuggestion {
  const SearchSuggestion({
    required this.text,
    required this.source,
    this.subtitle,
  });

  final String text;
  final SearchSuggestionSource source;
  final String? subtitle;
}

class _CachedSuggestionEntry {
  _CachedSuggestionEntry({required this.items, required this.storedAt});

  final List<SearchSuggestion> items;
  final DateTime storedAt;
}

typedef LocalSuggestionsLookup =
    Future<List<SearchSuggestion>> Function(String query, {int limit});

/// 3-Tier Real-Time Search Autocomplete Engine:
/// 1) Instant local SQLite matches (recent searches, favorites, artists, playlists)
/// 2) YouTube Music `get_search_suggestions` (WEB_REMIX, 2.5s timeout)
/// 3) Google YouTube Suggest fallback (2.5s timeout)
/// Includes case-insensitive deduplication, cap at 7 items, and 60-entry 5-min LRU cache.
class SearchSuggestionsService {
  SearchSuggestionsService({
    AppDatabase? database,
    this.localLookup,
    Dio? dio,
    DateTime Function()? now,
  }) : _db = database,
       _now = now ?? DateTime.now,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(milliseconds: 2500),
               receiveTimeout: const Duration(milliseconds: 2500),
               sendTimeout: const Duration(milliseconds: 2500),
             ),
           );

  static const String _ytMusicSuggestUrl =
      'https://music.youtube.com/youtubei/v1/music/get_search_suggestions?prettyPrint=false';
  static const String _googleSuggestUrl =
      'https://suggestqueries.google.com/complete/search';
  static const Duration _remoteTimeout = Duration(milliseconds: 2500);
  static const Duration _cacheTtl = Duration(minutes: 5);
  static const int _maxCacheEntries = 60;
  static const int maxSuggestions = 7;

  final AppDatabase? _db;
  @visibleForTesting
  final LocalSuggestionsLookup? localLookup;
  final Dio _dio;
  final DateTime Function() _now;
  final LinkedHashMap<String, _CachedSuggestionEntry> _cache =
      LinkedHashMap<String, _CachedSuggestionEntry>();

  /// Tier 1: Fast local SQLite matches (recent searches, liked tracks, artists, playlists).
  Future<List<SearchSuggestion>> fetchLocalSuggestions(
    String rawQuery, {
    int limit = 3,
  }) async {
    final query = rawQuery.trim();
    if (query.isEmpty) return const <SearchSuggestion>[];

    final custom = localLookup;
    if (custom != null) {
      return custom(query, limit: limit);
    }

    final db = _db;
    if (db == null) return const <SearchSuggestion>[];

    final lower = query.toLowerCase();
    final pattern = '%${_escapeLike(lower)}%';
    final out = <SearchSuggestion>[];
    final seen = <String>{};

    void addItem(String text, String? subtitle) {
      final clean = text.trim();
      if (clean.isEmpty) return;
      final key = clean.toLowerCase();
      if (!seen.add(key)) return;
      out.add(
        SearchSuggestion(
          text: clean,
          source: SearchSuggestionSource.local,
          subtitle: subtitle,
        ),
      );
    }

    try {
      // 1a. Recent searches (prefix prioritized)
      final recentRows = await db
          .customSelect(
            "SELECT query FROM recent_searches WHERE LOWER(query) LIKE ? ESCAPE '\\' "
            "ORDER BY CASE WHEN LOWER(query) LIKE ? ESCAPE '\\' THEN 0 ELSE 1 END, searched_at DESC LIMIT 4",
            variables: [
              Variable.withString(pattern),
              Variable.withString('${_escapeLike(lower)}%'),
            ],
          )
          .get();
      for (final r in recentRows) {
        addItem(r.read<String>('query'), 'Recent');
        if (out.length >= limit) return out;
      }

      // 1b. Playlists matching query
      final plRows = await db
          .customSelect(
            "SELECT name FROM playlists WHERE LOWER(name) LIKE ? ESCAPE '\\' "
            'ORDER BY updated_at DESC LIMIT 3',
            variables: [Variable.withString(pattern)],
          )
          .get();
      for (final r in plRows) {
        addItem(r.read<String>('name'), 'Playlist');
        if (out.length >= limit) return out;
      }

      // 1c. Favorite tracks & artists matching query
      final favRows = await db
          .customSelect(
            "SELECT t.title, t.artist FROM favorites f INNER JOIN tracks t ON t.id = f.track_id "
            "WHERE LOWER(t.title) LIKE ? ESCAPE '\\' OR LOWER(t.artist) LIKE ? ESCAPE '\\' "
            'ORDER BY f.liked_at DESC LIMIT 5',
            variables: [
              Variable.withString(pattern),
              Variable.withString(pattern),
            ],
          )
          .get();
      for (final r in favRows) {
        final artist = r.read<String>('artist').trim();
        final title = r.read<String>('title').trim();
        if (artist.toLowerCase().contains(lower)) {
          addItem(artist, 'Artist');
          if (out.length >= limit) return out;
        }
        if (title.toLowerCase().contains(lower)) {
          addItem(title, artist.isNotEmpty ? artist : 'Liked Song');
          if (out.length >= limit) return out;
        }
      }

      // 1d. History fallback if still under limit
      if (out.length < limit) {
        final histRows = await db
            .customSelect(
              "SELECT DISTINCT t.artist, t.title FROM history h INNER JOIN tracks t ON t.id = h.track_id "
              "WHERE LOWER(t.artist) LIKE ? ESCAPE '\\' OR LOWER(t.title) LIKE ? ESCAPE '\\' "
              'ORDER BY h.played_at DESC LIMIT 4',
              variables: [
                Variable.withString(pattern),
                Variable.withString(pattern),
              ],
            )
            .get();
        for (final r in histRows) {
          final artist = r.read<String>('artist').trim();
          final title = r.read<String>('title').trim();
          if (artist.toLowerCase().contains(lower)) {
            addItem(artist, 'Artist');
            if (out.length >= limit) return out;
          }
          if (title.toLowerCase().contains(lower)) {
            addItem(title, artist.isNotEmpty ? artist : 'Played');
            if (out.length >= limit) return out;
          }
        }
      }
    } catch (_) {}

    return out.take(limit).toList(growable: false);
  }

  /// Combines Tier 1 local suggestions + Tier 2 YT Music / Tier 3 Google Suggest.
  Future<List<SearchSuggestion>> fetchSuggestions(
    String rawQuery, {
    CancelToken? cancelToken,
  }) async {
    final query = rawQuery.trim();
    if (query.isEmpty) return const <SearchSuggestion>[];

    final cacheKey = query.toLowerCase();
    final localItems = await fetchLocalSuggestions(query, limit: 3);

    final cached = _getValidCache(cacheKey);
    if (cached != null) {
      return _mergeDedup(localItems, cached);
    }

    if (cancelToken?.isCancelled ?? false) {
      return localItems;
    }

    var remoteItems = await _fetchYoutubeMusicSuggestions(
      query,
      cancelToken: cancelToken,
    );
    if (remoteItems.isEmpty && !(cancelToken?.isCancelled ?? false)) {
      remoteItems = await _fetchGoogleSuggestFallback(
        query,
        cancelToken: cancelToken,
      );
    }

    if (remoteItems.isNotEmpty && !(cancelToken?.isCancelled ?? false)) {
      _putCache(cacheKey, remoteItems);
    }

    return _mergeDedup(localItems, remoteItems);
  }

  Future<List<SearchSuggestion>> _fetchYoutubeMusicSuggestions(
    String query, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .post<dynamic>(
            _ytMusicSuggestUrl,
            data: <String, dynamic>{
              'input': query,
              'context': <String, dynamic>{
                'client': <String, dynamic>{
                  'clientName': 'WEB_REMIX',
                  'clientVersion': '1.20241204.01.00',
                  'hl': 'en',
                  'gl': 'US',
                },
              },
            },
            options: Options(
              headers: const <String, String>{
                'Content-Type': 'application/json',
                'Origin': 'https://music.youtube.com',
                'Referer': 'https://music.youtube.com/',
              },
              receiveTimeout: _remoteTimeout,
              sendTimeout: _remoteTimeout,
            ),
            cancelToken: cancelToken,
          )
          .timeout(_remoteTimeout);
      return parseYoutubeMusicSuggestions(resp.data);
    } catch (_) {
      return const <SearchSuggestion>[];
    }
  }

  Future<List<SearchSuggestion>> _fetchGoogleSuggestFallback(
    String query, {
    CancelToken? cancelToken,
  }) async {
    try {
      final resp = await _dio
          .get<dynamic>(
            _googleSuggestUrl,
            queryParameters: <String, dynamic>{
              'client': 'firefox',
              'ds': 'yt',
              'q': query,
            },
            options: Options(
              receiveTimeout: _remoteTimeout,
              responseType: ResponseType.plain,
            ),
            cancelToken: cancelToken,
          )
          .timeout(_remoteTimeout);
      return parseGoogleSuggestResponse(resp.data);
    } catch (_) {
      return const <SearchSuggestion>[];
    }
  }

  @visibleForTesting
  static List<SearchSuggestion> parseYoutubeMusicSuggestions(dynamic payload) {
    final decoded = _decodeJsonIfString(payload);
    if (decoded is! Map) return const <SearchSuggestion>[];
    final results = <SearchSuggestion>[];
    final seen = <String>{};

    void addText(String raw) {
      final clean = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (clean.isEmpty) return;
      final key = clean.toLowerCase();
      if (!seen.add(key)) return;
      results.add(
        SearchSuggestion(
          text: clean,
          source: SearchSuggestionSource.youtubeMusic,
        ),
      );
    }

    final contents = decoded['contents'];
    if (contents is List) {
      for (final section in contents) {
        if (section is! Map) continue;
        final sectionRenderer = section['searchSuggestionsSectionRenderer'];
        if (sectionRenderer is! Map) continue;
        final items = sectionRenderer['contents'];
        if (items is! List) continue;
        for (final item in items) {
          if (item is! Map) continue;
          final sugRenderer = item['searchSuggestionRenderer'];
          if (sugRenderer is Map) {
            final navQuery = sugRenderer['navigationEndpoint']?['searchEndpoint']?['query']
                ?.toString();
            final runs = sugRenderer['suggestion']?['runs'];
            final runText = _joinRuns(runs);
            addText(
              (navQuery != null && navQuery.trim().isNotEmpty)
                  ? navQuery
                  : runText,
            );
          }
        }
      }
    }
    return results.take(maxSuggestions).toList(growable: false);
  }

  @visibleForTesting
  static List<SearchSuggestion> parseGoogleSuggestResponse(dynamic payload) {
    final decoded = _decodeJsonIfString(payload);
    if (decoded is! List || decoded.length < 2 || decoded[1] is! List) {
      return const <SearchSuggestion>[];
    }
    final out = <SearchSuggestion>[];
    final seen = <String>{};
    for (final entry in decoded[1] as List) {
      final text = entry?.toString().trim() ?? '';
      if (text.isEmpty) continue;
      final key = text.toLowerCase();
      if (!seen.add(key)) continue;
      out.add(
        SearchSuggestion(
          text: text,
          source: SearchSuggestionSource.webSuggest,
        ),
      );
      if (out.length >= maxSuggestions) break;
    }
    return out;
  }

  static String _joinRuns(dynamic runs) {
    if (runs is! List) return '';
    final buf = StringBuffer();
    for (final r in runs) {
      if (r is Map && r['text'] != null) {
        buf.write(r['text'].toString());
      }
    }
    return buf.toString();
  }

  static dynamic _decodeJsonIfString(dynamic payload) {
    if (payload is String) {
      try {
        return jsonDecode(payload);
      } catch (_) {
        return null;
      }
    }
    return payload;
  }

  static String _escapeLike(String input) {
    return input
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '\\%')
        .replaceAll('_', '\\_');
  }

  List<SearchSuggestion>? _getValidCache(String cacheKey) {
    final entry = _cache[cacheKey];
    if (entry == null) return null;
    if (_now().difference(entry.storedAt) > _cacheTtl) {
      _cache.remove(cacheKey);
      return null;
    }
    // Touch LRU order.
    _cache.remove(cacheKey);
    _cache[cacheKey] = entry;
    return entry.items;
  }

  void _putCache(String cacheKey, List<SearchSuggestion> items) {
    _cache.remove(cacheKey);
    while (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[cacheKey] = _CachedSuggestionEntry(items: items, storedAt: _now());
  }

  List<SearchSuggestion> _mergeDedup(
    List<SearchSuggestion> localItems,
    List<SearchSuggestion> remoteItems,
  ) {
    final out = <SearchSuggestion>[];
    final seen = <String>{};
    for (final item in [...localItems, ...remoteItems]) {
      final key = item.text.trim().toLowerCase();
      if (key.isEmpty || !seen.add(key)) continue;
      out.add(item);
      if (out.length >= maxSuggestions) break;
    }
    return List<SearchSuggestion>.unmodifiable(out);
  }
}

final searchSuggestionsServiceProvider = Provider<SearchSuggestionsService>((
  ref,
) {
  return SearchSuggestionsService(database: ref.watch(appDatabaseProvider));
});
