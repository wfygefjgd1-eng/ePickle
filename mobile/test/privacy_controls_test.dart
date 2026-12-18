import 'dart:io';

import 'package:dio/dio.dart';
import 'package:epickle/app_theme.dart';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/saved_video_player.dart';
import 'package:epickle/screens/search_feed_screen.dart';
import 'package:epickle/screens/video_feed_screen.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/mirror_ranker.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/translator.dart';
import 'package:epickle/services/watch_history.dart';
import 'package:epickle/widgets/player_settings_sheet.dart';
import 'package:epickle/widgets/video_like_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _first = VideoItem(url: 'https://demo.example/a', title: '城市漫步');
const _second = VideoItem(url: 'https://demo.example/b', title: '日落时分');

WatchHistory _records() => WatchHistory(
  supportDirectory: () async =>
      throw const FileSystemException('In-memory test'),
  now: () => DateTime(2026, 12, 17, 9, 5, 7),
);

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> _open(
  WidgetTester t,
  WatchHistory history, {
  double scale = 1,
  Translator? translator,
  Size size = const Size(393, 852),
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: history),
        if (translator != null) Provider.value(value: translator),
        ChangeNotifierProvider(create: (_) => AppSettings()),
        ChangeNotifierProvider(create: (_) => LayoutSettings()),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPlayerSettingsSheet(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await _tap(t, find.text('Open'));
  expect(find.text(_first.title), findsNothing);
  await _tap(t, find.text('隐私'));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  testWidgets(
    'like heart reflects swipes, repeated items, unlike, and safe tap area',
    (t) async {
      final history = _records();
      await history.load();
      t.view.physicalSize = const Size(393, 852);
      t.view.devicePixelRatio = 1;
      t.view.padding = const FakeViewPadding(bottom: 34);
      addTearDown(t.view.reset);
      Future<void> show(VideoItem item) async {
        await t.pumpWidget(
          ChangeNotifierProvider.value(
            value: history,
            child: MaterialApp(
              home: Scaffold(
                body: Stack(
                  children: [
                    VideoLikeButton(
                      item: item,
                      siteId: 'demo',
                      immersive: false,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      await show(_first);
      final button = find.byKey(const ValueKey('video_like'));
      final rect = t.getRect(button);
      expect(rect.width, greaterThanOrEqualTo(48));
      expect(rect.height, greaterThanOrEqualTo(48));
      expect(rect.bottom, lessThanOrEqualTo(852 - 34 - 135));
      expect(rect.right, lessThanOrEqualTo(393 - 10));
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      await t.tap(button);
      await t.pumpAndSettle();
      expect(
        t.widget<Icon>(find.byIcon(Icons.favorite_rounded)).color,
        VideoLikeButton.activeColor,
      );
      expect(history.likes.single.title, _first.title);
      await show(_second);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
      await show(_first);
      expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
      await t.tap(button);
      await t.pumpAndSettle();
      expect(history.likes, isEmpty);
      expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);
    },
    variant: platforms,
  );

  testWidgets(
    'privacy opens on timestamped history and only shows titles, like changes synchronize',
    (t) async {
      final history = _records();
      await history.record(_first);
      await history.toggleLike(_second);
      await _open(t, history);
      expect(find.text('历史记录'), findsOneWidget);
      expect(find.text('喜欢'), findsOneWidget);
      expect(find.text('我的收藏'), findsNothing);
      expect(find.text(_first.title), findsOneWidget);
      expect(find.text(_second.title), findsNothing);
      expect(find.textContaining('https://'), findsNothing);
      final stamp = find.text('2026-12-17  09:05:07');
      expect(
        t.widget<Text>(stamp).style!.fontSize,
        lessThan(t.widget<Text>(find.text(_first.title)).style!.fontSize!),
      );
      await _tap(t, find.text('喜欢'));
      expect(find.text(_first.title), findsNothing);
      expect(find.text(_second.title), findsOneWidget);
      await _tap(t, find.byTooltip('取消喜欢'));
      expect(history.likes, isEmpty);
      expect(history.items.single.title, _first.title);
      await _tap(t, find.text('收起'));
      expect(find.text(_first.title), findsNothing);
      await _tap(t, find.text('隐私'));
      expect(find.text(_first.title), findsOneWidget);
      expect(find.byIcon(Icons.favorite_rounded), findsNothing);
      await _tap(t, find.text('完成'));
    },
    variant: platforms,
  );

  testWidgets(
    'privacy uses existing Chinese titles, the old translator cache and safe on-demand translations',
    (t) async {
      SharedPreferences.setMockInitialValues({
        'translator_disk_v1':
            '{"en_zh-CN:Morning walk":"清晨漫步","en_zh-CN:Sunset at sea":"Sunset at sea"}',
      });
      final calls = <String>[];
      final dio = Dio()
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (request, handler) {
              final query = request.uri.queryParameters;
              calls.add(query['q']!);
              handler.resolve(
                Response(
                  requestOptions: request,
                  data: [
                    [
                      ['海上的日落'],
                    ],
                  ],
                ),
              );
            },
          ),
        );
      final translator = Translator(dio: dio);
      final history = _records();
      final first = _first.copyWith(title: 'Morning walk');
      final second = _second.copyWith(title: 'Sunset at sea');
      await history.record(first);
      await history.record(second);
      await history.toggleLike(second);
      await history.toggleLike(
        const VideoItem(
          url: 'https://stripchat.com/radio_room',
          title: 'radio_room',
        ),
        siteId: 'stripchat',
      );
      await history.toggleLike(
        const VideoItem(url: 'https://demo.example/a1', title: '原来的中文'),
      );
      await _open(t, history, translator: translator);
      expect(find.text('清晨漫步'), findsOneWidget);
      expect(find.text('海上的日落'), findsOneWidget);
      expect(find.text('直播'), findsNothing);
      expect(history.items.first.item.url, second.url);
      expect(history.items.first.time, DateTime(2026, 12, 17, 9, 5, 7));
      await _tap(t, find.text('喜欢'));
      expect(find.text('直播'), findsOneWidget);
      expect(find.text('radio_room'), findsOneWidget);
      expect(find.text('原来的中文'), findsOneWidget);
      expect(find.text('海上的日落'), findsOneWidget);
      expect(calls, ['Sunset at sea']);
      await translator.stopForWipe();
      dio.close();
    },
  );

  testWidgets(
    'small phone and enlarged type show more results without exposing favorites by default',
    (t) async {
      final history = _records();
      for (var i = 0; i < 9; i++) {
        await history.record(
          VideoItem(
            url: 'https://demo.example/$i',
            title: '第 $i 条非常长的视频标题，测试换行与溢出',
          ),
        );
      }
      await history.toggleLike(_first);
      await _open(t, history, scale: 1.8, size: const Size(320, 568));
      expect(find.textContaining('第 8 条'), findsOneWidget);
      expect(find.textContaining('第 0 条'), findsNothing);
      await _tap(t, find.textContaining('显示更多'));
      expect(find.textContaining('第 0 条'), findsOneWidget);
      await _tap(t, find.text('喜欢'));
      expect(find.text(_first.title), findsOneWidget);
      await _tap(t, find.text('清除痕迹并退出'));
      expect(find.textContaining('观看历史、喜欢'), findsOneWidget);
      await _tap(t, find.text('取消'));
      expect(history.items.length, 9);
      expect(history.likeCount, 1);
      await _tap(t, find.text('完成'));
      expect(t.takeException(), isNull);
    },
    variant: platforms,
  );

  testWidgets(
    'confirmed full reset clears preferences, drains writers and exits once',
    (t) async {
      const engine = MethodChannel('privacy_browser/engine');
      final calls = <String>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(engine, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(MirrorRanker.instance.reset);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('appearance_v1', 'test');
      await prefs.setString('mirror_rank_v1_android', 'test');
      final history = _records();
      await history.record(_first);
      await history.toggleLike(_first);
      await _open(t, history);
      await _tap(t, find.text('清除痕迹并退出'));
      expect(calls, isEmpty);
      await _tap(t, find.text('清理并退出'));
      expect(history.wiping, isTrue);
      expect(history.items, isEmpty);
      expect(history.likes, isEmpty);
      await MirrorRanker.instance.persistNow();
      expect(prefs.getKeys(), isEmpty);
      expect(calls, ['nuclearWipe', 'exitApp']);
    },
  );

  test(
    'replay restores the exact parser, provider, episode and a fresh stream lookup',
    () async {
      final layout = LayoutSettings();
      for (final site in SourceCatalog.all.where((s) => s.ready)) {
        final entry = SavedVideo(
          _first.copyWith(episode: 3, directUrl: 'https://expired.invalid/1'),
          siteId: site.id,
        );
        final player = savedVideoPlayer(entry, layout);
        if (site.kind == SiteKind.live) {
          final live = player as VideoFeedScreen;
          expect(live.autoStart, isTrue);
          expect(live.site?.id, site.id);
          expect(live.initialItems.single.url, _first.url);
        } else {
          final vod = player as SearchFeedScreen;
          expect(vod.site?.id, site.id);
          expect(vod.source, SearchSource.forSite(site));
          expect(vod.items.single.episode, 3);
          expect(vod.items.single.directUrl, isNull);
        }
      }
      await layout.addCustomSite('https://demo.example', parser: 'langmei');
      final custom = layout.customSites.single.site;
      final entry = SavedVideo(_first, siteId: custom.id);
      final vod = savedVideoPlayer(entry, layout) as SearchFeedScreen;
      expect(vod.site?.id, custom.id);
      expect(vod.source, SearchSource.langmei);
      await layout.removeCustomUrl('https://demo.example');
      expect(savedVideoPlayer(entry, layout), isNull);
      expect(
        savedVideoPlayer(
          SavedVideo(const VideoItem(url: 'file:///tmp/test', title: 'broken')),
          layout,
        ),
        isNull,
      );
    },
  );
}
