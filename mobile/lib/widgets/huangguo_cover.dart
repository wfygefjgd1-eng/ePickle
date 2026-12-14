import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../services/huangguo_api.dart';
import '../utils/hg_cover_log.dart';
import '../utils/http_headers.dart';
import '../utils/native_browser_http.dart';

/// Both on-site browsing and global search receive encrypted portrait images.
/// Always use the native loader and recreate its state when a URL changes.
Widget huangGuoCover(VideoItem item) {
  final thumb = item.thumb;
  if (thumb == null || thumb.isEmpty) {
    return const Center(child: Icon(Icons.movie_creation_outlined, size: 28));
  }
  return _HgCover(key: ValueKey(thumb), url: thumb);
}

class _HgCover extends StatefulWidget {
  const _HgCover({super.key, required this.url});
  final String url;

  @override
  State<_HgCover> createState() => _HgCoverState();
}

class _HgCoverState extends State<_HgCover> {
  /// In-memory cover cache: bounded LRU (re-insertion refreshes recency).
  static final _mem = <String, Uint8List>{};
  static const _maxBytes = 16 * 1024 * 1024;
  static int _cachedBytes = 0;
  static final _pending = <String, Future<Uint8List?>>{};

  static Future<Uint8List?> _fetch(String url) async {
    try {
      final bytes = await NativeBrowserHttp.getBytes(
        url,
        headers: AppHttpHeaders.forMediaUrl(url),
        timeout: const Duration(seconds: 8),
        aesKeyHex: HuangGuoApi.mediaAesKey,
        aesIvHex: HuangGuoApi.mediaAesIv,
      );
      if (bytes == null || bytes.isEmpty) return null;
      if (bytes.lengthInBytes <= _maxBytes) {
        _cachedBytes -= _mem.remove(url)?.lengthInBytes ?? 0;
        _mem[url] = bytes;
        _cachedBytes += bytes.lengthInBytes;
        while (_cachedBytes > _maxBytes || _mem.length > 150) {
          _cachedBytes -= _mem.remove(_mem.keys.first)!.lengthInBytes;
        }
      }
      return bytes;
    } finally {
      _pending.remove(url);
    }
  }

  Uint8List? _bytes;
  bool _loading = false;

  String get _cacheKey => widget.url;

  @override
  void initState() {
    super.initState();
    HgCoverLog.retrySignal.addListener(_onRetrySignal);
    final hit = _mem.remove(_cacheKey);
    if (hit != null) {
      // Re-insert to refresh LRU recency.
      _mem[_cacheKey] = hit;
      _bytes = hit;
    } else {
      unawaited(_loadNative());
    }
  }

  @override
  void dispose() {
    HgCoverLog.retrySignal.removeListener(_onRetrySignal);
    super.dispose();
  }

  void _onRetrySignal() {
    if (!mounted || _bytes != null || _loading) return;
    unawaited(_loadNative());
  }

  Future<void> _loadNative() async {
    if (_loading) return;
    _loading = true;
    try {
      final bytes = await _pending.putIfAbsent(
        _cacheKey,
        () => _fetch(_cacheKey),
      );
      if (!mounted) return;
      if (bytes == null) HgCoverLog.add('cover native failed');
      setState(() => _bytes = bytes);
    } catch (e) {
      HgCoverLog.add('cover native error: ${e.runtimeType}');
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = _bytes;
    if (b != null) {
      return Image.memory(
        b,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        // Grid cells are ~100-150px wide; decode at that size to keep the
        // image cache small instead of pinning full CDN resolution.
        cacheWidth: 320,
        errorBuilder: (_, __, ___) {
          if (identical(_mem[_cacheKey], b)) {
            _cachedBytes -= _mem.remove(_cacheKey)!.lengthInBytes;
          }
          HgCoverLog.add('cover decode error');
          return const Icon(Icons.broken_image_outlined);
        },
      );
    }
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: _loading ? null : const Icon(Icons.broken_image_outlined),
    );
  }
}
