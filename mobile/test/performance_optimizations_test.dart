import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/services/mirror_ranker.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/utils/url_text.dart';
import 'package:epickle/widgets/site_logo.dart';
import 'package:epickle/widgets/video_player_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _RouteAdapter implements HttpClientAdapter {
  _RouteAdapter(this.handler);
  final (int, String) Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final (code, body) = handler(options);
    return ResponseBody.fromBytes(
      Uint8List.fromList(utf8.encode(body)),
      code,
      headers: const {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakePlayerPlatform extends VideoPlayerPlatform {
  int _nextId = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async =>
      ++_nextId;

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final ctrl = StreamController<VideoEvent>(onCancel: () async {});
    ctrl.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(minutes: 4),
        size: const Size(1280, 720),
      ),
    );
    return ctrl.stream;
  }

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.expand();
}

void main() {
  test('UrlBaseText.withoutTrailingSlash drops at most one trailing slash', () {
    expect(''.withoutTrailingSlash, '');
    expect('https://example.test'.withoutTrailingSlash, 'https://example.test');
    expect(
      'https://example.test/'.withoutTrailingSlash,
      'https://example.test',
    );
    expect(
      'https://example.test//'.withoutTrailingSlash,
      'https://example.test/',
    );
  });

  test('MirrorRanker.isSiteDown honors healthy manual override domain', () {
    SharedPreferences.setMockInitialValues({});
    final ranker = MirrorRanker.instance..reset();
    const site = SiteDef(
      id: 'perf_test_site',
      name: 'PerfTest',
      kind: SiteKind.video,
      tags: [],
      letter: 'P',
      color: 0xFF336699,
      mirrors: ['https://m1.perf.test/', 'https://m2.perf.test'],
    );
    ranker.onFetchOutcome(site.id, 'https://m1.perf.test/', ok: false, ms: 0);
    ranker.onFetchOutcome(site.id, 'https://m2.perf.test/', ok: false, ms: 0);
    expect(ranker.isSiteDown(site), isTrue);

    // Pinning an extra custom domain with no failures keeps the site alive.
    ranker.setManualBase(site.id, 'https://custom.perf.test/');
    ranker.onFetchOutcome(
      site.id,
      'https://custom.perf.test',
      ok: true,
      ms: 120,
    );
    expect(ranker.isSiteDown(site), isFalse);

    ranker.onFetchOutcome(
      site.id,
      'https://custom.perf.test/',
      ok: false,
      ms: 0,
    );
    expect(ranker.isSiteDown(site), isTrue);
    ranker.reset();
  });

  test(
    'PhubApi offloads >=32KB DOM backfill via background isolate and preserves metadata',
    () async {
      // Card 1 has title attr so chunk pass sees it, but its phncdn thumbnail
      // lives on the ancestor container BEFORE view_video.php?viewkey= (so it
      // is outside chunk 1 and forces DOM backfill). Card 2 has only anchor
      // text (no title/alt attr), discovered solely by the DOM pass.
      final padding = '<!-- ${'x' * 36000} -->';
      final html = '''
        <ul id="videoListSearchResults">
          $padding
          <li data-poster="https://di.phncdn.com/videos/backfill_1.jpg">
            <a href="/view_video.php?viewkey=ph65aa11bb22" title="Sunrise ocean documentary">
              <span class="bgEffect time">12:34</span>
            </a>
          </li>
          <li>
            <a href="/view_video.php?viewkey=ph65cc33dd44">Sunrise harbour timelapse</a>
            <var class="duration">05:10</var>
          </li>
        </ul>
      ''';
      expect(html.length, greaterThanOrEqualTo(32 * 1024));
      final dio = Dio(BaseOptions(responseType: ResponseType.plain))
        ..httpClientAdapter = _RouteAdapter((_) => (200, html));
      final items = await PhubApi(dio: dio).search('sunrise');
      expect(items.map((e) => e.viewkey), ['ph65aa11bb22', 'ph65cc33dd44']);
      expect(items[0].thumb, 'https://di.phncdn.com/videos/backfill_1.jpg');
      expect(items[0].duration, '12:34');
      expect(items[1].title, 'Sunrise harbour timelapse');
      expect(items[1].duration, '05:10');
    },
  );

  test(
    'HuangGuoApi precompiled regexes and >=32KB search isolate parse cards and HLS duration',
    () async {
      final pad = '<!-- ${'p' * 35000} -->';
      final dio = Dio(BaseOptions(responseType: ResponseType.plain))
        ..httpClientAdapter = _RouteAdapter((options) {
          final path = options.uri.path;
          if (path.contains('/search/video/')) {
            return (
              200,
              '''
              <html><body>$pad
                <div class="hg-search-results">
                  <div class="hg-drama-card" data-track-id="901" data-track-title="星河 &amp; 归途">
                    <img src="https://img.hg.test/cover-placeholder.jpg">
                    <img data-src="https://img.hg.test/901.webp">
                    <span class="hg-drama-card__score">9.4分</span>
                    <span class="hg-drama-card__episode">全24集</span>
                  </div>
                </div>
              </body></html>
              ''',
            );
          }
          if (path == '/video/901/') {
            return (
              200,
              '''
              <html><body>
                <a href="/video/901/ep-1/">1</a>
                <a href="/video/901/ep-3/">3</a>
                <script id="videoInitialData" type="application/json">
                  {"title":"星河归途","epPlaySrcs":{"1":"https://cdn.hg.test/master.m3u8"}}
                </script>
              </body></html>
              ''',
            );
          }
          if (path == '/master.m3u8') {
            return (
              200,
              '#EXTM3U\r\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=800000\r\n'
              'low.m3u8\r\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=2400000\r\n'
              'high.m3u8\r\n',
            );
          }
          if (path == '/high.m3u8') {
            return (
              200,
              '#EXTM3U\n#EXTINF:10.4,\na.ts\n#EXTINF:14.6,\nb.ts\n',
            );
          }
          return (404, '');
        });

      final api = HuangGuoApi(dio: dio);
      final results = await api.search('星河');
      expect(results, hasLength(1));
      expect(results.single.title, '星河 & 归途');
      expect(results.single.thumb, 'https://img.hg.test/901.webp');
      expect(results.single.score, '9.4分');
      expect(results.single.badge, '全24集');

      final detail = await api.getVideoDetail(results.single.url);
      expect(detail.durationSec, 25);
      expect(detail.streams.single.url, 'https://cdn.hg.test/master.m3u8');
    },
  );

  testWidgets('SiteLogo constrains favicon decode width by size and DPR', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SiteLogo(site: SourceCatalog.pornhub, size: 32),
        ),
      ),
    );
    final img = tester.widget<CachedNetworkImage>(
      find.byType(CachedNetworkImage),
    );
    expect(img.memCacheWidth, 64);
  });

  testWidgets(
    'VideoPlayerPage drag-seek updates slider continuously without redundant text rebuilds',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prevPlatform = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = _FakePlayerPlatform();
      addTearDown(() {
        VideoPlayerPlatform.instance = prevPlatform;
      });

      final controller = VideoPlayerController.networkUrl(
        Uri.parse('https://cdn.example.test/v.mp4'),
      );
      await controller.initialize();

      final page = PageController();
      final slider = ValueNotifier<double>(0.25); // 1:00 of 4:00
      final current = ValueNotifier<String>('1:00');
      final total = ValueNotifier<String>('4:00');
      final speed = ValueNotifier<String>('');
      final settings = AppSettings();
      await settings.load();

      final previews = <double>[];
      double? committed;

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: VideoPlayerPage(
                items: const [],
                currentIndex: 0,
                controller: controller,
                pageLoading: false,
                muted: false,
                immersive: true,
                isLive: false,
                pageCtrl: page,
                sliderValue: slider,
                currentTime: current,
                totalTime: total,
                titleText: 'Clip',
                speedLabel: speed,
                livePaused: false,
                onPageChanged: (_) {},
                onMute: () {},
                onFullscreen: () {},
                onBack: () {},
                onOpenSettings: () {},
                onLiveToggle: () {},
                onSeekPreview: previews.add,
                onSeekStart: () {},
                onSeekEnd: (r) => committed = r,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Screen width in test view is 800 logical px, 240s per screen width ->
      // 1 second = 3.333 px. First move crosses kTouchSlop (18px) to start the
      // horizontal drag; subsequent moves report deltaX from that start point.
      final gesture = await tester.startGesture(const Offset(200, 300));
      await gesture.moveBy(const Offset(20, 0)); // wins horizontal drag arena
      await tester.pump();

      await gesture.moveBy(const Offset(20, 0)); // +6s -> 1:06
      await tester.pump();
      expect(find.text('+6秒 → 1:06'), findsOneWidget);
      final previewElementBefore = tester.element(find.text('+6秒 → 1:06'));
      final previewWidgetBefore = previewElementBefore.widget;

      await gesture.moveBy(const Offset(0.4, 0)); // still +6s (no setState)
      await tester.pump();
      expect(
        identical(
          tester.element(find.text('+6秒 → 1:06')).widget,
          previewWidgetBefore,
        ),
        isTrue,
      );

      await gesture.moveBy(const Offset(20, 0)); // +12s -> 1:12
      await tester.pump();
      expect(find.text('+12秒 → 1:12'), findsOneWidget);

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 350));
      expect(previews.length, greaterThanOrEqualTo(3));
      // 1:12 out of 4:00 (240s) = 72 / 240 = 0.30
      expect(committed, closeTo(0.30, 0.01));

      await tester.pumpWidget(const SizedBox.shrink());
      await controller.dispose();
      page.dispose();
      slider.dispose();
      current.dispose();
      total.dispose();
      speed.dispose();
      settings.dispose();
    },
  );
}
