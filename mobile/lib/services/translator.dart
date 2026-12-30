import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/http_client.dart';

/// Free Google Translate endpoint + memory/disk cache.
class Translator {
  Translator({Dio? dio})
    : _dio =
          dio ??
          AppHttpClient.create(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 20),
          );

  final Dio _dio;
  final Map<String, String> _cache = {};
  static const _diskKey = 'translator_disk_v1';
  // 200 keeps translation coverage for a long session while keeping the
  // per-flush SharedPreferences write small (the whole cache is re-encoded
  // as one string on every burst of title translations).
  static const _maxDiskEntries = 200;
  final _pending = <String, Future<String?>>{};
  Future<void>? _diskLoad;
  bool _diskLoaded = false;
  Timer? _persistTimer;
  Future<void>? _persisting;
  bool _persistQueued = false;
  bool _wiping = false;
  final _activeRequests = <CancelToken>{};
  final _titleQueue = Queue<Completer<void>>();
  int _activeTitles = 0;

  Future<String> savedTitleToZh(
    String title, {
    required bool Function() isCurrent,
  }) => visibleTitleToZh(title, isCurrent: isCurrent);

  /// Directory and saved rows share five workers. Do not translate rows
  /// scrolled offscreen while waiting for a slot.
  Future<String> visibleTitleToZh(
    String title, {
    required bool Function() isCurrent,
  }) async {
    if (_wiping || !needsTranslation(title)) return title;
    if (_activeTitles >= 5) {
      final slot = Completer<void>();
      _titleQueue.addLast(slot);
      await slot.future;
    } else {
      _activeTitles++;
    }
    try {
      if (_wiping || !isCurrent()) return title;
      return await enToZh(title);
    } finally {
      if (_titleQueue.isNotEmpty) {
        _titleQueue.removeFirst().complete();
      } else {
        _activeTitles--;
      }
    }
  }

  Future<void> stopForWipe() async {
    _wiping = true;
    _persistTimer?.cancel();
    _persistQueued = false;
    for (final token in _activeRequests.toList(growable: false)) {
      if (!token.isCancelled) token.cancel('privacy reset');
    }
    _activeRequests.clear();
    _cache.clear();
    await _persisting;
  }

  static final _zhRe = RegExp(r'[\u4e00-\u9fff]');

  bool containsChinese(String text) => _zhRe.hasMatch(text);

  Future<void> _ensureDisk() async {
    if (_diskLoaded) return;
    await (_diskLoad ??= _loadDisk().whenComplete(() {
      _diskLoad = null;
    }));
  }

  Future<void> _loadDisk() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_wiping) return;
      final raw = p.getString(_diskKey);
      if (raw != null && raw.isNotEmpty) {
        final map = jsonDecode(raw);
        if (map is Map) {
          map.forEach((k, v) {
            if (k is String && v is String && k.isNotEmpty && v.isNotEmpty) {
              // An old cached response that just echoes the source text
              // would otherwise leave an untranslated title stuck forever.
              if (k == 'en_zh-CN:$v' && !containsChinese(v)) return;
              _cache.putIfAbsent(k, () => v);
            }
          });
        }
      }
      // Enforce the cap on load too: if the disk file somehow holds more than
      // max entries, keep only the newest tail so the 1-add/1-remove eviction
      // can never pin the cache above the cap for the whole session.
      if (_cache.length > _maxDiskEntries) {
        final keys = _cache.keys.toList();
        for (final k in keys.take(keys.length - _maxDiskEntries)) {
          _cache.remove(k);
        }
      }
      // Only a successful load arms the disk cache; a one-off transient
      // failure (plugin missing / store locked) must not disable it for the
      // entire session.
      _diskLoaded = true;
    } catch (_) {}
  }

  Future<void> _persistDisk() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_wiping) return;
      final entries = _cache.entries.toList();
      // Keep newest-ish tail if oversized
      final slice = entries.length > _maxDiskEntries
          ? entries.sublist(entries.length - _maxDiskEntries)
          : entries;
      final map = <String, String>{for (final e in slice) e.key: e.value};
      await p.setString(_diskKey, jsonEncode(map));
    } catch (_) {}
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 750), () {
      unawaited(_flushPersist());
    });
  }

  Future<void> _flushPersist() async {
    if (_wiping) return;
    if (_persisting != null) {
      _persistQueued = true;
      return;
    }
    do {
      _persistQueued = false;
      await (_persisting = _persistDisk());
      _persisting = null;
    } while (_persistQueued && !_wiping);
  }

  // Keep the existing English cache keys. Japanese titles with kanji also
  // contain Han characters, so identify kana before skipping Chinese titles.
  static final _otherScript = RegExp(
    r'[\u3040-\u30ff\uac00-\ud7af\u0400-\u04ff\u0e00-\u0e7f]',
  );
  static bool needsTranslation(String text) =>
      text.trim().isNotEmpty &&
      !_url.hasMatch(text) &&
      (_otherScript.hasMatch(text) || !_zhRe.hasMatch(text));
  static final _url = RegExp(r'https?://', caseSensitive: false);

  Future<String> enToZh(String text) async => _translate(
    text,
    from: _otherScript.hasMatch(text) ? 'auto' : 'en',
    to: 'zh-CN',
  );

  Future<String> zhToEn(String text) async =>
      _translate(text, from: 'zh-CN', to: 'en');

  Future<String> _translate(
    String text, {
    required String from,
    required String to,
  }) async {
    final raw = text.trim();
    if (_wiping || raw.isEmpty) return text;
    if (from == 'en' && to.startsWith('zh') && containsChinese(raw)) {
      return text;
    }
    await _ensureDisk();
    if (_wiping) return text;
    final key = '${from}_$to:$raw';
    final hit = _cache[key];
    if (hit != null) {
      // LinkedHashMap 重复赋值不改变顺序:命中也要摘下重插才是真 LRU,
      // 否则长会话里高频命中但早期插入的译文会先被挤出、反复重翻。
      _cache.remove(key);
      _cache[key] = hit;
      return hit;
    }
    final pending = _pending.putIfAbsent(key, () {
      return _fetch(raw, key, from, to).whenComplete(() {
        _pending.remove(key);
      });
    });
    return await pending ?? text;
  }

  Future<String?> _fetch(String raw, String key, String from, String to) async {
    final token = CancelToken();
    _activeRequests.add(token);
    try {
      final encoded = Uri.encodeQueryComponent(
        raw.length > 4500 ? raw.substring(0, 4500) : raw,
      );
      // Auto-detect non-English Latin titles too, while keeping the old
      // en_zh-CN cache keys for already translated English titles.
      final source = from == 'en' && to == 'zh-CN' ? 'auto' : from;
      final url =
          'https://translate.googleapis.com/translate_a/single?client=gtx&sl=$source&tl=$to&dt=t&q=$encoded';
      // Must request JSON — AppHttpClient defaults to plain text.
      final res = await _dio.get(
        url,
        options: Options(responseType: ResponseType.json),
        cancelToken: token,
      );
      dynamic data = res.data;
      if (data is String) {
        try {
          data = jsonDecode(data);
        } catch (_) {
          return null;
        }
      }
      if (data is! List || data.isEmpty || data[0] is! List) return null;
      final buf = StringBuffer();
      for (final part in data[0] as List) {
        if (part is List && part.isNotEmpty && part[0] != null) {
          buf.write(part[0]);
        }
      }
      final out = buf.toString().trim();
      if (_wiping || out.isEmpty) return null;
      final result = out;
      if (_looksLikeGarbageTitle(result) && !_looksLikeGarbageTitle(raw)) {
        return null;
      }
      _cache.remove(key);
      _cache[key] = result;
      // Bound RAM the same way disk is bounded: evict the oldest entry once
      // the in-memory cache exceeds the disk cap on a long scrolling session.
      if (_cache.length > _maxDiskEntries) {
        _cache.remove(_cache.keys.first);
      }
      // Batch bursts of title translations into a single disk write.
      _schedulePersist();
      return result;
    } catch (_) {
      return null;
    } finally {
      _activeRequests.remove(token);
    }
  }

  Future<List<String>> batchEnToZh(
    List<String> texts, {
    bool Function()? isCurrent,
  }) async {
    if (texts.isEmpty) return [];
    await _ensureDisk();
    final out = List<String>.of(texts);
    var next = 0;
    Future<void> worker() async {
      while (next < texts.length && (isCurrent?.call() ?? true)) {
        final index = next++;
        out[index] = await enToZh(texts[index]);
      }
    }

    await Future.wait(List.generate(texts.length.clamp(1, 5), (_) => worker()));
    return out;
  }

  static bool _looksLikeGarbageTitle(String t) {
    final s = t.toLowerCase();
    if (s.contains('奖得主') || s.contains('award') || s.contains('winner')) {
      if (s.length < 40) return true;
    }
    if (s.contains('点击') && s.contains('下载')) return true;
    if (s.contains('广告')) return true;
    return false;
  }
}
