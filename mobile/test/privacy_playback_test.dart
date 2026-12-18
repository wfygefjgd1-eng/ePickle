import 'dart:async';
import 'dart:io';

import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/saved_videos_page.dart';
import 'package:epickle/screens/search_feed_screen.dart';
import 'package:epickle/screens/video_feed_screen.dart';
import 'package:epickle/widgets/stripchat_live_view.dart';
import 'package:epickle/services/app_route_observer.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/mitao_api.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/player_chrome.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/watch_history.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:epickle/widgets/player_settings_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _Decoder extends VideoPlayerPlatform {
  int ids = 0;
  final plays = <int>[];
  final urls = <int, String>{};
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = ++ids;
    urls[id] = options.dataSource.uri!;
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 3),
      size: const Size(480, 270),
    ),
  );
  @override
  Future<void> play(int playerId) async {
    plays.add(playerId);
  }

  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool value) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<Duration> getPosition(int playerId) async =>
      const Duration(seconds: 4);
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const ColoredBox(color: Colors.blueGrey);
}

const _videos = [
  VideoItem(url: 'https://fixture.test/a', title: '秋天的海岸'),
  VideoItem(url: 'https://fixture.test/b', title: '夜幕下的桥'),
  VideoItem(url: 'https://fixture.test/c', title: '雨后城市'),
];

class _Api extends Fake implements GenericSiteApi {
  @override
  Future<VideoDetail> getVideoDetail(
    SiteDef site,
    String url, {
    int outDecodeDepth = 0,
  }) async {
    final item = _videos.firstWhere((e) => e.url == url);
    return VideoDetail(
      url: url,
      title: item.title,
      durationSec: 180,
      streams: [StreamQuality(url: '$url.mp4', width: 480, height: 270)],
    );
  }

  @override
  void cancelRequests([String reason = 'cancelled']) {}
}

Future<(_Decoder, WatchHistory)> _openPlayerApp(
  WidgetTester t,
  DateTime Function() now,
) async {
  SharedPreferences.setMockInitialValues({});
  final messenger = t.binding.defaultBinaryMessenger;
  for (final name in ['method', 'accelerometer']) {
    messenger.setMockMethodCallHandler(
      MethodChannel('dev.fluttercommunity.plus/sensors/$name'),
      (call) async => null,
    );
  }
  messenger.setMockMessageHandler(
    'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
    (message) async =>
        const StandardMessageCodec().encodeMessage(<Object?>[null]),
  );
  final before = VideoPlayerPlatform.instance;
  final decoder = _Decoder();
  VideoPlayerPlatform.instance = decoder;
  addTearDown(() => VideoPlayerPlatform.instance = before);
  t.view.physicalSize = const Size(393, 852);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);

  final history = WatchHistory(
    supportDirectory: () async => throw const FileSystemException(),
    now: now,
  );
  final settings = AppSettings();
  final layout = LayoutSettings();
  final site = SourceCatalog.xnxx;
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: layout),
        ChangeNotifierProvider.value(value: history),
        ChangeNotifierProvider(create: (_) => PlayerChrome()),
        Provider<GenericSiteApi>(create: (_) => _Api()),
        Provider(create: (_) => PhubApi()),
        Provider(create: (_) => XvideosApi()),
        Provider(create: (_) => MitaoApi()),
        Provider(create: (_) => HuangGuoApi(settings: settings)),
      ],
      child: MaterialApp(
        navigatorObservers: [appRouteObserver],
        home: Scaffold(
          body: Builder(
            builder: (ctx) => Column(
              children: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).push(
                    MaterialPageRoute(
                      builder: (_) => SearchFeedScreen(
                        items: _videos,
                        source: SearchSource.generic,
                        site: site,
                      ),
                    ),
                  ),
                  child: const Text('play'),
                ),
                TextButton(
                  onPressed: () => showPlayerSettingsSheet(ctx),
                  child: const Text('settings'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  return (decoder, history);
}

void main() {
  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  const variants = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets(
    'like in the swipe player, leave, and replay the actual title from privacy',
    (t) async {
      var clock = DateTime(2026, 12, 17, 12, 10);
      final (decoder, history) = await _openPlayerApp(t, () => clock);
      final heart = find.byKey(const ValueKey('video_like'));
      await tap(t, find.text('play'));
      expect(history.items.map((v) => v.title), [_videos[0].title]);
      expect(decoder.urls[decoder.plays.last], 'https://fixture.test/a.mp4');
      await tap(t, heart);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(history.likes.single.item.url, _videos[0].url);
      await t.drag(find.byType(PageView), const Offset(0, -670));
      await t.pumpAndSettle();
      expect(history.items.map((v) => v.title), [
        _videos[1].title,
        _videos[0].title,
      ]);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      expect(decoder.urls[decoder.plays.last], 'https://fixture.test/b.mp4');
      clock = clock.add(const Duration(seconds: 30));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pumpAndSettle();
      expect(history.items.first.time, clock);
      clock = clock.add(const Duration(minutes: 1));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(history.items.first.time, clock);
      expect(history.items, hasLength(2));
      // Replay a saved entry directly over a playing feed. Returning to the
      // previous route must restore the correct video and heart.
      await tap(t, find.byIcon(Icons.settings));
      await tap(t, find.text('隐私'));
      await tap(t, find.text('喜欢'));
      await tap(t, find.text(_videos[0].title));
      expect(decoder.urls[decoder.plays.last], 'https://fixture.test/a.mp4');
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      await tap(t, find.byIcon(Icons.arrow_back_ios_new));
      expect(find.text('完成'), findsOneWidget);
      expect(find.byTooltip('取消喜欢'), findsOneWidget);
      expect(decoder.urls[decoder.plays.last], 'https://fixture.test/a.mp4');
      await tap(t, find.text('完成'));
      expect(decoder.urls[decoder.plays.last], 'https://fixture.test/b.mp4');
      expect(history.items.first.title, _videos[1].title);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      clock = clock.add(const Duration(minutes: 5));
      await tap(t, find.byIcon(Icons.arrow_back_ios_new));
      expect(history.items.first.time, clock);
      await tap(t, find.text('settings'));
      await tap(t, find.text('隐私'));
      expect(find.text(_videos[2].title), findsNothing);
      await tap(t, find.text('喜欢'));
      await tap(t, find.text(_videos[0].title));
      expect(find.byType(SearchFeedScreen), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      expect(history.items.first.title, _videos[0].title);
      expect(decoder.urls[decoder.plays.last], 'https://fixture.test/a.mp4');
      await tap(t, heart);
      expect(history.likes, isEmpty);
      await tap(t, find.byIcon(Icons.arrow_back_ios_new));
      expect(find.text('点按爱心，把视频或直播加入喜欢'), findsOneWidget);
      await tap(t, find.text('历史记录'));
      await tap(t, find.text(_videos[1].title));
      expect(decoder.urls[decoder.plays.last], 'https://fixture.test/b.mp4');
      expect(history.items, hasLength(2));
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text(_videos[1].title), findsOneWidget);
      expect(find.text('历史记录'), findsOneWidget);
      await tap(t, find.text('完成'));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 4));
    },

    variant: variants,
  );

  testWidgets(
    'saved pages remain open after system and player back, with correct playback and hearts',
    (t) async {
      final (decoder, history) = await _openPlayerApp(
        t,
        () => DateTime(2026, 12, 18),
      );
      await history.record(_videos.first, siteId: 'xnxx');
      await history.toggleLike(_videos.last, siteId: 'xnxx');
      for (final likes in [false, true]) {
        final item = likes ? _videos.last : _videos.first;
        final ctx = t.element(find.text('play'));
        unawaited(
          Navigator.of(ctx).push(
            MaterialPageRoute<void>(
              builder: (_) => SavedVideosPage(likes: likes),
            ),
          ),
        );
        await t.pumpAndSettle();
        await tap(t, find.text(item.title));
        expect(decoder.urls[decoder.plays.last], '${item.url}.mp4');
        expect(
          find.byIcon(
            likes ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          ),
          findsOneWidget,
        );
        if (likes) {
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
        } else {
          await tap(t, find.byIcon(Icons.arrow_back_ios_new));
        }
        expect(find.byType(SavedVideosPage), findsOneWidget);
        expect(find.text(likes ? '喜欢' : '历史记录'), findsOneWidget);
        expect(find.text(item.title), findsOneWidget);
        await tap(t, find.byTooltip('返回'));
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 4));
    },
    variant: variants,
  );

  testWidgets(
    'live rooms can be liked and reopened without recording playback or failures',
    (t) async {
      var clock = DateTime(2026, 12, 18, 13, 20);
      final (decoder, history) = await _openPlayerApp(t, () => clock);
      final messenger = t.binding.defaultBinaryMessenger;
      const control = 'epickle/stripchat_live_control';
      messenger.setMockMethodCallHandler(
        const MethodChannel(control),
        (call) async => null,
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
        call,
      ) async {
        if (call.method == 'create') return 17;
        if (call.method == 'resize') {
          return {
            'width': call.arguments['width'],
            'height': call.arguments['height'],
          };
        }
        return null;
      });
      Future<void> signal(String method, Object args) async {
        await messenger.handlePlatformMessage(
          control,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, args),
          ),
          null,
        );
        await t.pumpAndSettle();
      }

      int playbackId() {
        final args =
            t.widget<AndroidView>(find.byType(AndroidView)).creationParams
                as Map;
        return args['playbackId'] as int;
      }

      const room = VideoItem(
        url: 'https://stripchat.com/fixture',
        title: '测试直播间',
      );
      final site = SourceCatalog.liveSites.firstWhere((s) => s.isStripchat);
      final ctx = t.element(find.text('play'));
      unawaited(
        Navigator.of(ctx).push(
          MaterialPageRoute<void>(
            builder: (_) => VideoFeedScreen(
              site: site,
              initialItems: const [room],
              autoStart: true,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(LiveRoomCover), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final heart = find.byKey(const ValueKey('video_like'));
      expect(heart, findsOneWidget);
      expect(decoder.urls, isEmpty);
      expect(history.items, isEmpty);
      final first = playbackId();
      await signal('onVideoPlaying', first);
      expect(find.byType(LiveRoomCover), findsNothing);
      await tap(t, heart);
      expect(history.items, isEmpty);
      expect(history.likes.single.isLive, isTrue);
      expect(history.likes.single.item.url, room.url);
      expect(history.likes.single.siteId, site.id);
      clock = clock.add(const Duration(minutes: 2));
      await tap(t, find.byTooltip('返回'));
      expect(history.items, isEmpty);
      clock = clock.add(const Duration(days: 1));
      await tap(t, find.text('settings'));
      await tap(t, find.text('隐私'));
      expect(find.text(room.title), findsNothing);
      await tap(t, find.text('喜欢'));
      expect(find.text('直播'), findsOneWidget);
      await tap(t, find.text(room.title));
      final second = playbackId();
      expect(second, isNot(first));
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      await signal('onVideoPlaying', first);
      expect(history.items, isEmpty);
      await signal('onLiveFailed', {'id': second, 'message': '主播已下播'});
      await tap(t, find.byTooltip('返回'));
      expect(history.items, isEmpty);
      expect(find.text('直播'), findsOneWidget);
      await tap(t, find.byTooltip('取消喜欢'));
      expect(history.likes, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 4));
    },
    variant: variants,
  );
}
