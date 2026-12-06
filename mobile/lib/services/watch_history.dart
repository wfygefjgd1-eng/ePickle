import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/video_item.dart';
import '../utils/file_utils.dart';

/// Local watch history (newest first). Survives app restarts.
///
/// Stored as a JSON file under Application Support (NOT UserDefaults):
/// - sensitive browsing history is kept out of iCloud backups (the file is
///   marked excluded-from-backup on iOS);
/// - the native privacy wipe clears Application Support together with the
///   rest of the app data.
class WatchHistory extends ChangeNotifier {
  static const _kFileName = 'watch_history_v1.json';
  static const maxItems = 100;

  WatchHistory({Future<Directory> Function()? supportDirectory})
      : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirectory;
  Future<void>? _loading;
  final List<VideoItem> _items = [];
  bool _ready = false;

  Future<void>? _writing;
  bool _dirty = false;
  File? _file;

  bool get ready => _ready;

  Future<File> _historyFile() async {
    final cached = _file;
    if (cached != null) return cached;
    final dir = await _supportDirectory();
    final f = File('${dir.path}/$_kFileName');
    _file = f;
    return f;
  }

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final f = await _historyFile();
      if (await f.exists()) {
        if (Platform.isIOS) await FileUtils.excludeFromBackup(f.path);
        final raw = await f.readAsString();
        if (raw.isNotEmpty) {
          // 顶层必须是 List：合法 JSON 但顶层是 Map（并发写坏/外部改写）
          // 时强转会抛 TypeError 被外层吞掉，下一次 record() 就会用空列表
          // 覆盖文件、把整份历史清掉。类型不符则按空列表处理（循环空转，
          // 后续 _ready 流程照常走）。
          final decoded = jsonDecode(raw);
          final list = decoded is List ? decoded : const <dynamic>[];
          for (final e in list) {
            if (e is! Map) continue;
            // One malformed entry must not discard the whole history:
            // skip it and keep every valid item.
            try {
              final m = Map<String, dynamic>.from(e);
              final url = m['url'] is String ? (m['url'] as String).trim() : '';
              if (url.isEmpty) continue;
              _items.add(VideoItem(
                url: url,
                title:
                    m['title'] is String ? (m['title'] as String).trim() : '',
                duration: m['duration'] is String
                    ? (m['duration'] as String).trim()
                    : '-',
                thumb:
                    m['thumb'] is String ? (m['thumb'] as String).trim() : null,
                // 剧集信息缺省为 null：旧历史文件没有这两个键，向后兼容。
                episode: m['episode'] is int ? m['episode'] as int : null,
                episodeTotal:
                    m['episodeTotal'] is int ? m['episodeTotal'] as int : null,
              ));
              if (_items.length >= maxItems) break;
            } catch (_) {
              continue;
            }
          }
        }
      }
    } catch (_) {
      // Missing/corrupt file or unavailable storage → start empty.
    }
    _ready = true;
    notifyListeners();
  }

  Future<void> record(VideoItem item) async {
    final url = item.url.trim();
    if (url.isEmpty) return;
    if (!_ready) await load();
    final key = item.viewkey;
    _items.removeWhere((e) => e.viewkey == key ||
        (e.episode == item.episode && e.url.trim() == url));
    _items.insert(
      0,
      VideoItem(
        url: url,
        title: item.title,
        duration: item.duration,
        thumb: item.thumb,
        // 剧集标识必须透传：viewkey 对剧集是 '$url#ep$episode'，丢掉后
        // 同一部剧的不同集在历史里坍缩成同一条。
        episode: item.episode,
        episodeTotal: item.episodeTotal,
      ),
    );
    if (_items.length > maxItems) {
      _items.removeRange(maxItems, _items.length);
    }
    notifyListeners();
    await _persist();
  }

  Future<void> clear() async {
    if (!_ready) await load();
    if (_items.isNotEmpty) {
      _items.clear();
      notifyListeners();
    }
    await _persist();
  }

  Future<void> _persist() {
    _dirty = true;
    return _writing ??= _flush();
  }

  Future<void> _flush() async {
    try {
      final file = await _historyFile();
      final pending = File('${file.path}.pending');
      do {
        _dirty = false;
        final data = _serialize();
        await pending.writeAsString(jsonEncode(data), flush: true);
        if (Platform.isIOS) await FileUtils.excludeFromBackup(pending.path);
        await pending.rename(file.path);
      } while (_dirty);
    } on Exception {
      // Storage can be unavailable. The next change retries the latest state.
    } finally {
      _writing = null;
    }
  }

  List<Map<String, dynamic>> _serialize() {
    return _items.map((e) {
      final m = <String, dynamic>{
        'url': e.url,
        'title': e.title,
        'duration': e.duration,
        'thumb': e.thumb,
      };
      if (e.episode != null) m['episode'] = e.episode;
      if (e.episodeTotal != null) m['episodeTotal'] = e.episodeTotal;
      return m;
    }).toList();
  }
}
