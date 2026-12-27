import 'package:video_player_media_kit/video_player_media_kit.dart';
import 'dart:async' show Timer;
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_player.dart';
import 'services/app_settings.dart';
import 'services/cache_manager.dart';
import 'services/layout_settings.dart';
import 'services/launch_reset.dart';
import 'services/mirror_ranker.dart';
import 'services/source_catalog.dart';
import 'services/watch_history.dart';
import 'utils/http_client.dart';

Future<void> main() async {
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
    } catch (_) {
      runApp(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('重置未完成，请检查存储空间后重试'),
                  FilledButton(onPressed: main, child: const Text('重新尝试')),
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
    if (!reset) CacheManager.clearOnLaunch();
    // Probe every site's mirrors in the background so the first real request
    // of each card already knows the fastest domain (30-min TTL, failures
    // refresh immediately). Covers all ready catalog sites + user customs.
    //
    // Starts 800ms after the first frame. The probe queue is trimmed per run
    // (best mirror + unknown/failing backups, ≤3 per site) so it no longer
    // crawls through every catalog domain; the home-page prewarm wave starts
    // at ~600ms — DURING detection — so the two light waves share the pipe
    // and the first card is warm by the time the user picks it. The home
    // badge (MirrorRanker.probing) shows progress while probing runs.
    Timer(const Duration(milliseconds: 800), () {
      final allSites = <SiteDef>[
        ...SourceCatalog.all.where((s) => s.ready),
        ...layout.customSites.map((c) => c.site),
      ];
      // ignore: unawaited_futures
      MirrorRanker.instance.warmup(sites: allSites);
    });
  });

  runApp(PlayerApp(settings: settings, layout: layout, history: history));
}
