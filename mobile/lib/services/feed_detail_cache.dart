import '../models/video_item.dart';

/// Single-use details staged by Home. Keep signed stream URLs briefly and
/// let the first foreground player join the exact request already in progress.
class FeedDetailCache {
  FeedDetailCache._();

  static final _map = <String, (DateTime, VideoDetail)>{};
  static final _pending = <String, Future<VideoDetail?>>{};
  static const maxEntries = 64;
  static const _lifetime = Duration(minutes: 5);

  static VideoDetail? take(String url) {
    final entry = _map.remove(url);
    if (entry == null || DateTime.now().difference(entry.$1) >= _lifetime) {
      return null;
    }
    return entry.$2;
  }

  static void put(String url, VideoDetail detail) {
    if (url.isEmpty) return;
    _map.remove(url);
    _map[url] = (DateTime.now(), detail);
    while (_map.length > maxEntries) {
      _map.remove(_map.keys.first);
    }
  }

  static Future<VideoDetail?> stage(
    String url,
    Future<VideoDetail?> Function() fetch, {
    required bool Function() isCurrent,
  }) async {
    if (_pending.containsKey(url)) return null;
    final request = fetch();
    _pending[url] = request;
    try {
      final detail = await request;
      if (detail == null ||
          !identical(_pending[url], request) ||
          !isCurrent()) {
        return null;
      }
      put(url, detail);
      return detail;
    } finally {
      if (identical(_pending[url], request)) _pending.remove(url);
    }
  }

  /// Called after [take] misses. A failed background request should not
  /// force browser fallback, nor start a retry on a page that has closed.
  static Future<VideoDetail> resolve(
    String url,
    Future<VideoDetail> Function() fetch, {
    required bool Function() isCurrent,
  }) async {
    final request = _pending.remove(url);
    if (request != null) {
      VideoDetail? detail;
      try {
        detail = await request;
      } catch (_) {
        // Fall through to normal foreground resolution.
      }
      if (detail != null) return detail;
      if (!isCurrent()) throw StateError('Playback request expired');
    }
    return fetch();
  }

  static void clearAll() {
    _map.clear();
    _pending.clear();
  }
}
