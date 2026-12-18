import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/video_item.dart';
import '../utils/file_utils.dart';
import 'source_catalog.dart';

/// A title and a stable page reference. Never persist stream URLs, headers,
/// thumbnails or a copy of the player's detail response.
class SavedVideo {
  factory SavedVideo(VideoItem video, {String? siteId, DateTime? time}) {
    final site = siteId ?? _legacySite(video.url)?.id;
    final live = isLiveItem(video, site);
    return SavedVideo._(
      VideoItem(
        url: video.url.trim(),
        title: video.title.trim(),
        episode: video.episode,
        episodeTotal: video.episodeTotal,
        duration: live ? 'LIVE' : '-',
      ),
      site,
      time,
    );
  }

  SavedVideo._(this.item, this.siteId, this.time);

  bool get isLive => item.duration == 'LIVE';

  static bool isLiveItem(VideoItem item, String? id) {
    if (item.duration == 'LIVE') return true;
    if (id == null) return _legacySite(item.url)?.kind == SiteKind.live;
    return SourceCatalog.byId(id)?.kind == SiteKind.live ||
        id.startsWith('custom_stripchat_') ||
        id.startsWith('custom_chaturbate_');
  }

  static final _han = RegExp(r'[\u4e00-\u9fff]');
  static bool hasChinese(String text) => _han.hasMatch(text);

  SavedVideo withTitle(String title) =>
      SavedVideo._(item.copyWith(title: title), siteId, time);

  final VideoItem item;
  final String? siteId;
  // Versions before 2.8.81 stored no date. Never invent one on upgrade.
  final DateTime? time;

  String get title => item.title.isEmpty ? '未命名视频' : item.title;
  late final String key = keyFor(item, siteId);

  static SiteDef? _legacySite(String url) {
    final host = Uri.tryParse(url)?.host;
    if (host == null || host.isEmpty) return null;
    final video = SourceCatalog.videoSiteForHost(host);
    if (video != null) return video;
    for (final site in SourceCatalog.liveSites) {
      for (final base in site.mirrors) {
        final domain = Uri.tryParse(base)?.host;
        if (domain != null && (host == domain || host.endsWith('.$domain'))) {
          return site;
        }
      }
    }
    return null;
  }

  static String keyFor(VideoItem item, String? siteId) {
    final site = siteId ?? _legacySite(item.url)?.id;
    final uri = Uri.tryParse(item.url.trim());
    if (uri != null && isLiveItem(item, site)) {
      // Room links can differ by mirror, case, trailing slash and query.
      final room = uri.pathSegments.where((e) => e.isNotEmpty).lastOrNull;
      if (room != null) {
        return '${site ?? uri.host}\u0000live:${room.toLowerCase()}';
      }
    }
    // Generic sites rotate between mirrors. Within the same provider a path
    // still denotes the same video. Keep different episodes and sites apart.
    final view = item.viewkey;
    final id =
        site != null &&
            uri != null &&
            uri.hasAuthority &&
            (item.episode != null || view == item.url)
        ? '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}${item.episode == null ? '' : '#ep${item.episode}'}'
        : view;
    return '${site ?? ''}\u0000$id';
  }

  factory SavedVideo.fromJson(Map data) {
    String? string(String key) =>
        data[key] is String ? (data[key] as String).trim() : null;
    final url = string('url');
    if (url == null || url.isEmpty) {
      throw const FormatException('Missing video');
    }
    final timestamp = data['time'];
    return SavedVideo(
      VideoItem(
        url: url,
        title: string('title') ?? '',
        duration: data['isLive'] == true ? 'LIVE' : '-',
        episode: data['episode'] is int ? data['episode'] : null,
        episodeTotal: data['episodeTotal'] is int ? data['episodeTotal'] : null,
      ),
      siteId: string('siteId'),
      time: timestamp is int && timestamp > 0 && timestamp <= 8640000000000000
          ? DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          : null,
    );
  }

  Map<String, Object?> toJson() => {
    'url': item.url,
    'title': item.title,
    if (siteId != null) 'siteId': siteId,
    if (isLive) 'isLive': true,
    if (time != null) 'time': time!.millisecondsSinceEpoch,
    if (item.episode != null) 'episode': item.episode,
    if (item.episodeTotal != null) 'episodeTotal': item.episodeTotal,
  };
}

/// The current playback session owns the exit timestamp. A retiring route
/// cannot move its video ahead of one played by a newer route.
class WatchSession {
  WatchSession(this._history);
  final WatchHistory _history;
  final Object _owner = Object();
  bool _playing = false;
  String? _lastPlayed;

  void started(VideoItem item, {String? siteId, String? title}) {
    if (SavedVideo.isLiveItem(item, siteId)) {
      leaving();
      _lastPlayed = null;
      return;
    }
    _playing = true;
    _lastPlayed = SavedVideo.keyFor(item, siteId);
    final label = title?.trim();
    // Episode titles carry the number. A detail page sometimes returns the
    // series name alone, or the page URL when it cannot find a title.
    final useDetail =
        label != null &&
        label.isNotEmpty &&
        !label.startsWith('https://') &&
        !label.startsWith('http://') &&
        (!SavedVideo.hasChinese(item.title) || SavedVideo.hasChinese(label)) &&
        (item.episode == null || item.title.trim().isEmpty);
    unawaited(
      _history.record(
        useDetail ? item.copyWith(title: label) : item,
        siteId: siteId,
        owner: _owner,
      ),
    );
  }

  /// A retained WebView sends its first-frame event only once. Restoring a
  /// different, still-loading room must not create a new history entry.
  void resumed(VideoItem item, {String? siteId, String? title}) {
    if (_playing || _lastPlayed != SavedVideo.keyFor(item, siteId)) return;
    started(item, siteId: siteId, title: title);
  }

  void leaving() {
    if (!_playing) return;
    _playing = false;
    unawaited(_history._touch(_owner));
  }
}

/// Local, newest-first watch history and independent, uncapped likes.
/// The v1 list stays readable. The files live in Application Support, outside
/// preferences, and are excluded from iOS backups before atomic replacement.
class WatchHistory extends ChangeNotifier {
  WatchHistory({
    Future<Directory> Function()? supportDirectory,
    DateTime Function()? now,
  }) : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
       _now = now ?? DateTime.now;

  static const maxItems = 100;
  static const _historyName = 'watch_history_v1.json';
  static const _likesName = 'liked_videos_v1.json';

  final Future<Directory> Function() _supportDirectory;
  final DateTime Function() _now;
  Directory? _directory;
  Future<void>? _loading;
  Future<void>? _writing;
  final _dirty = <String>{};
  final _items = <SavedVideo>[];
  final _likes = <String, SavedVideo>{};
  Object? _owner;
  bool _ready = false;
  bool _wiping = false;
  bool get ready => _ready;
  bool get wiping => _wiping;
  List<SavedVideo> get items => List.unmodifiable(_items);
  List<SavedVideo> get likes =>
      List.unmodifiable(_likes.values.toList().reversed);
  int get likeCount => _likes.length;

  bool isLiked(VideoItem item, {String? siteId}) =>
      _likes.containsKey(SavedVideo.keyFor(item, siteId));

  Future<Directory> _dir() async => _directory ??= await _supportDirectory();
  Future<void> load() => _loading ??= _load();

  Future<List<SavedVideo>> _read(Directory dir, String name) async {
    final result = <String, SavedVideo>{};
    try {
      final file = File('${dir.path}/$name');
      if (!await file.exists()) return [];
      if (Platform.isIOS) await FileUtils.excludeFromBackup(file.path);
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];
      for (final row in decoded) {
        if (row is! Map) continue;
        try {
          final video = SavedVideo.fromJson(row);
          // 2.8.81 could include live sessions. Purge them on first read
          // without changing likes, timestamps or the order of VOD entries.
          if (name == _historyName && video.isLive) {
            _dirty.add(name);
            continue;
          }
          result.putIfAbsent(video.key, () => video);
          if (name == _historyName && result.length == maxItems) break;
        } on FormatException {
          continue;
        }
      }
    } on Exception {
      // An unreadable file must not prevent loading the other list.
    }
    return result.values.toList();
  }

  Future<void> _load() async {
    try {
      final dir = await _dir();
      final lists = await Future.wait([
        _read(dir, _historyName),
        _read(dir, _likesName),
      ]);
      if (_wiping) return;
      _items.addAll(lists[0]);
      for (final video in lists[1].reversed) {
        _likes[video.key] = video;
      }
      if (_dirty.isNotEmpty) await _persist(_historyName);
    } catch (_) {
      // Allow in-memory use if the device's private storage is unavailable.
    } finally {
      _ready = true;
      if (!_wiping) notifyListeners();
    }
  }

  Future<void> record(VideoItem item, {String? siteId, Object? owner}) async {
    if (_wiping || item.url.trim().isEmpty) return;
    final video = SavedVideo(item, siteId: siteId, time: _now());
    if (video.isLive) return;
    if (!_ready) await load();
    if (_wiping) return;
    _owner = owner;
    final key = video.key;
    final saved = _preferTranslated(video);
    _items.removeWhere((e) => e.key == key);
    _items.insert(0, saved);
    if (_items.length > maxItems) _items.removeLast();
    notifyListeners();
    await _persist(_historyName);
  }

  SavedVideo _preferTranslated(SavedVideo video) {
    if (video.isLive || SavedVideo.hasChinese(video.item.title)) return video;
    final like = _likes[video.key];
    if (like != null && SavedVideo.hasChinese(like.item.title)) {
      return video.withTitle(like.title);
    }
    final existing = _items.where((e) => e.key == video.key).firstOrNull;
    return existing != null && SavedVideo.hasChinese(existing.item.title)
        ? video.withTitle(existing.title)
        : video;
  }

  /// Apply a translation only to matching, still-saved titles. Never recreate
  /// removed entries, re-order likes or change playback/like timestamps.
  Future<void> translateTitle(
    String key,
    String original,
    String translated,
  ) async {
    final zh = translated.trim();
    if (_wiping || !SavedVideo.hasChinese(zh) || zh == original) return;
    if (!_ready) await load();
    if (_wiping) return;
    bool matches(SavedVideo video) =>
        video.key == key &&
        !video.isLive &&
        video.item.title == original.trim();
    final index = _items.indexWhere(matches);
    final like = _likes[key];
    final updateLike = like != null && matches(like);
    if (index < 0 && !updateLike) return;
    if (index >= 0) {
      _items[index] = _items[index].withTitle(zh);
      _dirty.add(_historyName);
    }
    if (updateLike) _likes[key] = like.withTitle(zh);
    notifyListeners();
    await _persist(updateLike ? _likesName : _historyName);
  }

  Future<void> _touch(Object owner) async {
    if (_wiping || _loading == null) return;
    if (!_ready) await load();
    if (_wiping || !identical(owner, _owner) || _items.isEmpty) return;
    final current = _items.first;
    final now = _now();
    if (current.time?.millisecondsSinceEpoch == now.millisecondsSinceEpoch) {
      return;
    }
    _items[0] = SavedVideo(current.item, siteId: current.siteId, time: now);
    // A route may be disposing while Flutter is walking the widget tree.
    scheduleMicrotask(() {
      if (!_wiping) notifyListeners();
    });
    await _persist(_historyName);
  }

  Future<void> toggleLike(VideoItem item, {String? siteId}) async {
    if (_wiping || item.url.trim().isEmpty) return;
    if (!_ready) await load();
    if (_wiping) return;
    final video = SavedVideo(item, siteId: siteId, time: _now());
    if (_likes.remove(video.key) == null) {
      _likes[video.key] = _preferTranslated(video);
    }
    notifyListeners();
    await _persist(_likesName);
  }

  Future<void> clear() async {
    if (!_ready) await load();
    if (_wiping) return;
    _owner = null;
    _items.clear();
    if (_likes.isNotEmpty) _dirty.add(_likesName);
    _likes.clear();
    notifyListeners();
    await _persist(_historyName);
  }

  /// Latch before any await. Late playback, backgrounding, and dispose events
  /// must not recreate a file after the user confirms a full reset.
  Future<void> wipeForExit() async {
    _wiping = true;
    _owner = null;
    _items.clear();
    _likes.clear();
    _dirty.clear();
    notifyListeners();
    await _loading;
    await _writing;
    try {
      final dir = await _dir();
      for (final name in [_historyName, _likesName]) {
        for (final suffix in ['', '.pending']) {
          try {
            await File('${dir.path}/$name$suffix').delete();
          } on FileSystemException {
            // Files need not exist. The native wipe also removes this directory.
          }
        }
      }
    } catch (_) {
      // Continue with the native wipe even without path_provider.
    }
  }

  Future<void> _persist(String name) {
    _dirty.add(name);
    return _writing ??= _flush();
  }

  Future<void> _flush() async {
    final retry = <String>{};
    try {
      final dir = await _dir();
      while (_dirty.isNotEmpty && !_wiping) {
        final name = _dirty.first;
        _dirty.remove(name);
        try {
          final file = File('${dir.path}/$name');
          final pending = File('${file.path}.pending');
          final entries = name == _historyName ? _items : likes;
          await pending.writeAsString(jsonEncode(entries), flush: true);
          if (Platform.isIOS) await FileUtils.excludeFromBackup(pending.path);
          await pending.rename(file.path);
          retry.remove(name);
        } on Exception {
          // A failure in one file must not block the other or spin on retry.
          retry.add(name);
        }
      }
    } catch (_) {
      // A later interaction will retry when storage becomes available.
    } finally {
      if (!_wiping) _dirty.addAll(retry);
      _writing = null;
    }
  }
}
