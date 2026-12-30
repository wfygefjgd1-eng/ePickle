import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'watch_history.dart';

class InvalidLaunchChoice extends StateError {
  InvalidLaunchChoice() : super('无法读取重置选项');
}

/// Runs before loading any stores, never on a foreground transition.
class LaunchReset {
  static const key = 'reset_on_cold_start';
  static const channel = MethodChannel('privacy_browser/engine');
  static final enabled = ValueNotifier(true);
  static Future<bool>? _preparing;

  static Future<void> save(bool next) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(key, next)) throw StateError('保存失败');
    enabled.value = next;
  }

  /// Timing out a platform call does not stop native file deletion. A retry
  /// must join that call until it really completes, even after the UI timeout.
  static Future<bool> prepare({
    Duration timeout = const Duration(seconds: 20),
  }) {
    final active = _preparing ??= _prepare().whenComplete(() {
      _preparing = null;
    });
    return active.timeout(timeout);
  }

  static Future<bool> _prepare() async {
    final prefs = await SharedPreferences.getInstance();
    // A malformed value is not authorization to discard retained data.
    final raw = prefs.get(key);
    enabled.value = switch (raw) {
      null || true || 'true' || 1 => true,
      false || 'false' || 0 => false,
      _ => throw InvalidLaunchChoice(),
    };
    if (!enabled.value) return false;
    await channel.invokeMethod<void>('resetOnLaunch');
    if (Platform.isAndroid || Platform.isIOS) {
      // Native cache cleanup may be best-effort. Do not let the app read a
      // surviving history or likes file after a supposedly successful reset.
      await WatchHistory.removeSavedFiles(
        await getApplicationSupportDirectory(),
      );
    }
    if (!await prefs.clear()) throw StateError('无法重置偏好设置');
    return true;
  }
}
