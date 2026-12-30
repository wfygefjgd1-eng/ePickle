import '../models/video_item.dart';

/// In-memory list cache per feed tab (player still disposed on leave).
/// Snapshots are window-capped around [FeedListSnapshot.index].
class FeedListCache {
  FeedListCache._();
  static final _map = <String, (DateTime, FeedListSnapshot)>{};
  static final _pending = <String, Future<List<VideoItem>>>{};
  static const maxEntries = 24;
  static const _lifetime = Duration(minutes: 10);

  /// Max items kept per tab snapshot (around current index).
  /// Reduced to 60 for mobile memory efficiency (was 100).
  static const maxItems = 60;

  /// Read the cached snapshot without removing it.
  static FeedListSnapshot? take(String kind) {
    final entry = _map[kind];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.$1) >= _lifetime) {
      _map.remove(kind);
      return null;
    }
    return entry.$2;
  }

  static void put(String kind, FeedListSnapshot snap) {
    if (snap.items.isEmpty) return;
    _map.remove(kind);
    _map[kind] = (DateTime.now(), snap.capped(maxItems));
    while (_map.length > maxEntries) {
      _map.remove(_map.keys.first);
    }
  }

  /// A tap during startup takes ownership of the pending list. Only the
  /// original request may populate the cache, and only before such a tap.
  static Future<List<VideoItem>> stageFirstPage(
    String key,
    Future<List<VideoItem>> Function() fetch, {
    required bool Function() isCurrent,
  }) async {
    final existing = _pending[key];
    if (existing != null) return existing;
    final request = fetch();
    _pending[key] = request;
    try {
      final items = await request;
      if (identical(_pending[key], request) &&
          isCurrent() &&
          items.isNotEmpty) {
        put(
          key,
          FeedListSnapshot(
            items: items,
            seen: {for (final item in items) item.viewkey},
            index: 0,
            sourcePage: 1,
          ),
        );
      }
      return items;
    } finally {
      if (identical(_pending[key], request)) _pending.remove(key);
    }
  }

  static Future<List<VideoItem>?> consumeFirstPage(String key) async {
    final snapshot = take(key);
    _map.remove(key);
    final pending = _pending.remove(key);
    if (snapshot?.sourcePage == 1) return snapshot!.items;
    if (pending == null) return null;
    try {
      final result = await pending;
      return result.isEmpty ? null : result;
    } catch (_) {
      // Warmup can use a shorter list of mirrors. Retry in the foreground.
      return null;
    }
  }

  static void clear(String kind) {
    _map.remove(kind);
    _pending.remove(kind);
  }

  static void clearAll() {
    _map.clear();
    _pending.clear();
  }
}

class FeedListSnapshot {
  FeedListSnapshot({
    required this.items,
    required this.seen,
    required this.index,
    this.sourcePage,
  });

  final List<VideoItem> items;
  final Set<String> seen;
  final int index;

  /// 随机页信息流（激进预加载暂存的"计划页"快照）：[items] 实际来自第
  /// [sourcePage] 页，信息流续抓从 sourcePage+1 开始。普通快照为 null
  /// （沿用按条数推页的规则），随机页信息流遇到 null 依旧清缓存走随机页，
  /// 保持原有的随机性。
  final int? sourcePage;

  /// Keep a window around [index]; rebuild [seen] for retained items.
  FeedListSnapshot capped(int max) {
    if (items.length <= max || max <= 0) {
      final i = items.isEmpty ? 0 : index.clamp(0, items.length - 1);
      return FeedListSnapshot(
        items: List<VideoItem>.from(items),
        seen: Set<String>.from(seen),
        index: i,
        sourcePage: sourcePage,
      );
    }
    final i = index.clamp(0, items.length - 1);
    final half = max ~/ 2;
    var start = (i - half).clamp(0, items.length);
    var end = (start + max).clamp(0, items.length);
    if (end - start < max) {
      start = (end - max).clamp(0, end);
    }
    final slice = items.sublist(start, end);
    final newIndex = (i - start).clamp(0, slice.length - 1);
    final newSeen = <String>{for (final e in slice) e.viewkey};
    return FeedListSnapshot(
      items: slice,
      seen: newSeen,
      index: newIndex,
      sourcePage: sourcePage,
    );
  }
}
