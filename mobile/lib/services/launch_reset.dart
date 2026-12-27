import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runs once before loading any stores, never on a foreground transition.
class LaunchReset {
  static const key = 'reset_on_cold_start';
  static const channel = MethodChannel('privacy_browser/engine');
  static final enabled = ValueNotifier(true);

  static Future<void> save(bool next) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(key, next)) throw StateError('保存失败');
    enabled.value = next;
  }

  static Future<bool> prepare() async {
    final prefs = await SharedPreferences.getInstance();
    enabled.value = prefs.getBool(key) ?? true;
    if (!enabled.value) return false;
    await channel.invokeMethod<void>('resetOnLaunch');
    if (!await prefs.clear()) throw StateError('无法重置偏好设置');
    return true;
  }
}
