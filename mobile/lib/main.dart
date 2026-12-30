import 'package:video_player_media_kit/video_player_media_kit.dart';
import 'dart:async' show Timer, TimeoutException;
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_player.dart';
import 'services/app_settings.dart';
import 'services/cache_manager.dart';
import 'services/layout_settings.dart';
import 'services/launch_reset.dart';
import 'services/mirror_ranker.dart';
import 'services/watch_history.dart';
import 'utils/http_client.dart';

Future<void>? _starting;

Future<void> main() => _starting ??= _start().whenComplete(() {
  _starting = null;
});

Future<void> _start() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Smoother scrolling on high-refresh displays (paired with native mode pick).
  if (Platform.isAndroid) {
    // ignore: unawaited_futures
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  var reset = false;
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      reset = await LaunchReset.prepare();
    } catch (error) {
      final needsChoice = error is InvalidLaunchChoice;
      var retrying = false;
      runApp(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    needsChoice
                        ? '无法读取冷启动设置。可先保留数据，进入后重新选择。'
                        : error is TimeoutException
                        ? '清理仍在进行，请稍后重试或重新启动应用'
                        : '重置未完成，请检查存储空间后重试',
                    textAlign: TextAlign.center,
                  ),
                  StatefulBuilder(
                    builder: (context, update) => FilledButton(
                      onPressed: retrying
                          ? null
                          : () async {
                              if (retrying) return;
                              update(() => retrying = true);
                              if (needsChoice) {
                                try {
                                  await LaunchReset.save(false);
                                } catch (_) {
                                  if (context.mounted) {
                                    update(() => retrying = false);
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(content: Text('保存失败，请重试')),
                                    );
                                  }
                                  return;
                                }
                              }
                              await main();
                            },
                      child: Text(
                        retrying
                            ? '正在重试…'
                            : needsChoice
                            ? '保留数据并打开'
                            : '重新尝试',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return;
    }
  }

  final settings = AppSettings();
  final layout = LayoutSettings();
  final history = WatchHistory();

  // History loads on first use. Discover the proxy while reading preferences
  // so the first feed request already has the correct network configuration.
  await Future.wait([
    AppHttpClient.refreshSystemProxy(),
    settings.load(),
    layout.load(),
    MirrorRanker.instance.load(),
  ]);

  if (Platform.isWindows) {
    // libmpv opens playlists and segments outside Dio. Propagate the user's
    // active local HTTP proxy before loading the native playback library.
    await AppHttpClient.configureWindowsMediaProxy();
    VideoPlayerMediaKit.ensureInitialized(windows: true);
  }

  // Wipe transient caches on every cold start so disk usage never grows
  // unbounded (the app has no download feature). Deferred to after the first
  // frame so the recursive temp-dir scan never competes with first paint.
  // Registered BEFORE runApp so the post-frame callback is guaranteed to land
  // on the first frame (a callback added after runApp races the warm-up frame).
  WidgetsBinding.instance.addPostFrameCallback((_) {
    // ignore: unawaited_futures
    if (reset) {
      CacheManager.markCleared();
    } else {
      CacheManager.clearOnLaunch();
    }
    // Only probe cards the user has enabled. Re-check before each queued
    // request in case visibility or the app lifecycle changed meanwhile.
    Timer(const Duration(milliseconds: 800), () {
      bool foreground() {
        final state = WidgetsBinding.instance.lifecycleState;
        return !history.wiping &&
            (state == null || state == AppLifecycleState.resumed);
      }

      if (!foreground()) return;
      MirrorRanker.instance.warmup(
        sites: layout.visibleSites,
        shouldProbe: (id) =>
            foreground() && layout.visibleSites.any((site) => site.id == id),
      );
    });
  });

  runApp(PlayerApp(settings: settings, layout: layout, history: history));
}
