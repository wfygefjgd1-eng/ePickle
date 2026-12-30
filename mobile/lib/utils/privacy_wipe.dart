import 'dart:io';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/feed_detail_cache.dart';
import '../services/feed_list_cache.dart';
import '../services/mirror_ranker.dart';
import '../services/media_prewarm.dart';
import '../services/translator.dart';
import '../services/watch_history.dart';
import 'hg_cover_log.dart';

/// Native privacy wipe: clears WebView data, cookies, cache, prefs, keychain.
class PrivacyWipe {
  static const _channel = MethodChannel('privacy_browser/engine');

  /// Only called after the destructive-action confirmation. Latch all
  /// writers first, then drain them before deleting any application data.
  static Future<void> clearAndExit(
    WatchHistory history, {
    Translator? translator,
  }) async {
    if (history.wiping) return;
    MediaPrewarm.instance.setEnabled(false);
    await Future.wait([
      history.wipeForExit(),
      if (translator != null) translator.stopForWipe(),
      MirrorRanker.instance.stopForWipe(),
    ]);
    try {
      await (await SharedPreferences.getInstance()).clear();
    } catch (_) {
      // The native wipe handles preferences even when the plugin is unavailable.
    }
    // Both native wipes delete the full cache and DB directories. Do not
    // initialize a cache database here just to delete it again on exit.
    HgCoverLog.clear();
    FeedDetailCache.clearAll();
    FeedListCache.clearAll();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await nuclearWipe();
    await exitApp();
  }

  static Future<void> nuclearWipe() async {
    if (Platform.isWindows) {
      await DefaultCacheManager().emptyCache();
      return;
    }
    try {
      await _channel.invokeMethod<void>('nuclearWipe');
    } on PlatformException {
      // channel may be unavailable on some platforms; ignore
    } on MissingPluginException {
      // not registered; ignore
    } catch (_) {
      // A non-conforming channel reply (TypeError etc.) must never interrupt
      // the wipe flow mid-exit.
    }
  }

  /// Lightweight per-launch wipe: clears WebView caches and URLCache only.
  /// Cookies, localStorage, preferences, history and keychain are preserved.
  static Future<void> clearLaunchCache() async {
    try {
      await _channel.invokeMethod<void>('clearLaunchCache');
    } on PlatformException {
      // channel may be unavailable on some platforms; ignore
    } on MissingPluginException {
      // not registered; ignore
    } catch (_) {
      // See nuclearWipe.
    }
  }

  static Future<void> exitApp() async {
    if (Platform.isWindows) exit(0);
    try {
      await _channel.invokeMethod<void>('exitApp');
    } on PlatformException {
      // ignore
    } on MissingPluginException {
      // ignore
    } catch (_) {
      // See nuclearWipe.
    }
  }
}
