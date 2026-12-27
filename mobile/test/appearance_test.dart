import 'package:epickle/app_player.dart';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/home_page.dart';
import 'package:epickle/screens/saved_videos_page.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/appearance.dart';
import 'package:epickle/services/feed_list_cache.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/watch_history.dart';
import 'package:epickle/widgets/player_settings_sheet.dart';
import 'package:epickle/widgets/site_search_bar.dart';
import 'package:epickle/widgets/tag_navigation.dart';
import 'package:epickle/widgets/video_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

void _cache(SiteDef site, SiteTag tag, {int count = 1}) {
  FeedListCache.put(
    'directory_${site.id}_${tag.id}',
    FeedListSnapshot(
      items: [
        for (var i = 0; i < count; i++)
          VideoItem(
            url: 'https://fixture.test/${tag.id}/$i',
            title: '示例 ${tag.label} $i',
            duration: '02:${10 + i}',
          ),
      ],
      seen: {},
      index: 0,
      sourcePage: 1,
    ),
  );
}

Future<(AppSettings, LayoutSettings)> _start(
  WidgetTester t, {
  Size size = const Size(393, 852),
  double scale = 1,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  PackageInfo.setMockInitialValues(
    appName: 'GaN',
    packageName: 'com.epickle.player',
    version: '2.8.82',
    buildNumber: '365',
    buildSignature: '',
  );
  final settings = AppSettings();
  final layout = LayoutSettings();
  await layout.load();
  for (final site in layout.enabledVideoSites) {
    if (site.directoryTags.isNotEmpty) _cache(site, site.directoryTags.first);
  }
  await t.pumpWidget(
    PlayerApp(
      settings: settings,
      layout: layout,
      history: WatchHistory(
        supportDirectory: () async => throw StateError('in-memory test'),
      ),
    ),
  );
  await t.pump(const Duration(milliseconds: 700));
  await t.pumpAndSettle();
  return (settings, layout);
}

Future<void> _tap(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  await t.tap(finder);
  await t.pumpAndSettle();
}

Future<void> _stop(WidgetTester t) async {
  await t.pumpWidget(const SizedBox.shrink());
  await t.pump(const Duration(seconds: 3));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(FeedListCache.clearAll);

  test(
    'stored legacy tones and unknown appearance fields migrate safely',
    () async {
      for (final old in [true, false]) {
        SharedPreferences.setMockInitialValues({'classic_theme': old});
        final settings = AppSettings();
        await settings.load();
        expect(settings.appearance.tone, old ? AppTone.orange : AppTone.blue);
        await settings.setAppearance(
          settings.appearance.copyWith(tone: AppTone.light),
        );
        final restarted = AppSettings();
        await restarted.load();
        expect(restarted.appearance.tone, AppTone.light);
      }
      expect(Appearance.decode('[broken').preset, LayoutPreset.cards);
      expect(Appearance.decode('[]', legacyOrange: true).tone, AppTone.orange);
      final partial = Appearance.decode(
        '{"tone":"light","home":"unknown","tags":"sidebar","liveFirst":4}',
      );
      expect(partial.tone, AppTone.light);
      expect(partial.home, HomeLayout.grid);
      expect(partial.tags, TagLayout.sidebar);
      expect(partial.liveFirst, isTrue);
      expect(partial.preset, isNull);
    },
  );

  testWidgets(
    'system follows brightness and explicit light wins in a dark OS',
    (t) async {
      t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
      final (s, _) = await _start(t);
      Brightness current() =>
          Theme.of(t.element(find.byType(HomePage))).brightness;
      expect(current(), Brightness.dark);
      t.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await t.pumpAndSettle();
      expect(current(), Brightness.light);
      t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await t.pumpAndSettle();
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('外观与布局'));
      await _tap(t, find.text('浅色'));
      expect(s.appearance.tone, AppTone.light);
      expect(current(), Brightness.light);
      expect(Theme.of(t.element(find.text('完成'))).brightness, Brightness.light);
      await _tap(t, find.text('分组列表'));
      expect(s.appearance.preset, LayoutPreset.grouped);
      expect(s.appearance.tone, AppTone.light);
      await _tap(t, find.text('分别调整布局'));
      await _tap(t, find.text('顶部横排'));
      await _tap(t, find.text('网格'));
      await _tap(t, find.text('直播放在点播前面'));
      expect(s.appearance.home, HomeLayout.grouped);
      expect(s.appearance.tags, TagLayout.horizontal);
      expect(s.appearance.videos, VideoLayout.grid);
      expect(s.appearance.liveFirst, isFalse);
      expect(find.text('自定义'), findsOneWidget);
      final restarted = AppSettings();
      await restarted.load();
      expect(restarted.appearance.encode(), s.appearance.encode());
      await _tap(t, find.text('恢复上版外观'));
      expect(s.appearance.preset, LayoutPreset.original);
      expect(s.appearance.search, SearchLayout.original);
      expect(s.appearance.tone, AppTone.blue);
      await _tap(t, find.text('完成'));
      expect(find.byTooltip('切换分组列表'), findsNothing);
      expect(find.text('GaN 2.8.82'), findsOneWidget);
      await _stop(t);
    },
  );

  testWidgets(
    'the search switch updates the home field and results and saves its choice',
    (t) async {
      final (s, _) = await _start(t);
      final initial = s.appearance;
      final field = _key('global_search_surface');
      expect(field, findsOneWidget);
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('外观与布局'));
      expect(find.text('搜索样式'), findsOneWidget);
      await _tap(t, find.text('原版'));
      await _tap(t, find.text('完成'));
      expect(field, findsNothing);
      final restored = AppSettings();
      await restored.load();
      expect(
        restored.appearance.encode(),
        initial.copyWith(search: SearchLayout.original).encode(),
      );
      await _tap(t, find.byTooltip('搜索'));
      expect(_key('compact_site_selector'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('外观与布局'));
      await _tap(t, find.text('新版'));
      await _tap(t, find.text('完成'));
      expect(field, findsOneWidget);
      expect(s.appearance.encode(), initial.encode());
      await _tap(t, _key('submit_search'));
      expect(find.text('搜索视频'), findsOneWidget);
      expect(field, findsOneWidget);
      await _stop(t);
    },
  );

  testWidgets(
    'home shortcuts sit below the fold and can be hidden without disabling private lists',
    (t) async {
      final (settings, layout) = await _start(t);
      final left = _key('home_history');
      final right = _key('home_likes');
      expect(settings.showSavedOnHome, isTrue);
      await t.ensureVisible(left);
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(left).dy,
        greaterThan(t.getBottomLeft(_key('platform_fold')).dy),
      );
      expect(t.getCenter(left).dy, t.getCenter(right).dy);
      expect(t.getCenter(left).dx, lessThan(t.getCenter(right).dx));
      expect(t.getSize(left).height, greaterThanOrEqualTo(48));
      for (final likes in [false, true]) {
        await _tap(t, likes ? right : left);
        expect(
          t.widget<SavedVideosPage>(find.byType(SavedVideosPage)).likes,
          likes,
        );
        await _tap(t, find.byTooltip('返回'));
      }
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('外观与布局'));
      await _tap(t, find.text('首页显示历史记录和喜欢'));
      await _tap(t, find.text('完成'));
      expect(left, findsNothing);
      expect(right, findsNothing);
      final restored = AppSettings();
      await restored.load();
      expect(restored.showSavedOnHome, isFalse);
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('隐私'));
      expect(find.text('历史记录'), findsOneWidget);
      expect(find.text('喜欢'), findsOneWidget);
      await _tap(t, find.text('完成'));
      await layout.setEnabledVideoIds(
        layout.enabledVideoSites.take(4).map((e) => e.id).toList(),
      );
      await settings.setShowSavedOnHome(true);
      await t.pumpAndSettle();
      expect(_key('platform_fold'), findsNothing);
      expect(left, findsOneWidget);
      expect(right, findsOneWidget);
      await _stop(t);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('Windows opens all enabled cards without a fold switch', (
    t,
  ) async {
    final (_, layout) = await _start(t);
    expect(layout.enabledVideoSites.length, greaterThan(8));
    expect(_key('open_${layout.enabledVideoSites.last.id}'), findsOneWidget);
    expect(_key('platform_fold'), findsNothing);
    await _stop(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets(
    'home fold and quick switch survive restart without changing other layouts',
    (t) async {
      final (s, layout) = await _start(t);
      final sites = layout.enabledVideoSites;
      final lives = layout.enabledLiveSites;
      expect(find.text('GaN'), findsOneWidget);
      expect(find.text('v2.8.82'), findsOneWidget);
      expect(
        t.getTopLeft(_key('open_${lives.first.id}')).dy,
        lessThan(t.getTopLeft(_key('open_${sites.first.id}')).dy),
      );
      expect(
        t.getTopLeft(_key('open_${sites.first.id}')).dy,
        equals(t.getTopLeft(_key('open_${sites[1].id}')).dy),
      );
      expect(_key('open_${sites.last.id}'), findsNothing);
      expect(t.getSize(_key('platform_fold')).height, greaterThanOrEqualTo(44));
      await _tap(t, _key('platform_fold'));
      expect(_key('open_${sites.last.id}'), findsOneWidget);
      await _tap(t, find.byTooltip('切换分组列表'));
      expect(s.appearance.home, HomeLayout.grouped);
      expect(find.text('GaN'), findsOneWidget);
      expect(s.appearance.tags, TagLayout.horizontal);
      expect(s.appearance.videos, VideoLayout.grid);
      final restored = AppSettings();
      await restored.load();
      expect(restored.videoExpanded, isTrue);
      expect(restored.appearance.home, HomeLayout.grouped);
      await _tap(t, find.byTooltip('切换双列卡片'));
      await _tap(t, _key('platform_fold'));
      expect(s.videoExpanded, isFalse);
      await layout.setEnabledVideoIds(
        sites.take(8).map((site) => site.id).toList(),
      );
      await t.pumpAndSettle();
      expect(_key('platform_fold'), findsNothing);
      await _stop(t);
    },
  );

  testWidgets(
    'management switches, default live and drag order persist independently',
    (t) async {
      final (s, layout) = await _start(t);
      final first = layout.enabledVideoIds.first;
      final second = layout.enabledVideoIds[1];
      final other = layout.enabledLiveSites.firstWhere(
        (site) => site.id != layout.liveId,
      );
      await _tap(t, find.text('管理'));
      await _tap(t, find.byTooltip('设为默认直播').first);
      expect(layout.liveSite?.id, other.id);
      await _tap(t, _key('visible_$first'));
      expect(layout.enabledVideoSites.first.id, second);
      await _tap(t, _key('visible_$first'));
      expect(layout.enabledVideoSites.first.id, first);
      final handles = find.byIcon(Icons.drag_handle_rounded);
      final start = t.getCenter(handles.first);
      final end = t.getCenter(handles.at(1));
      final gesture = await t.startGesture(start);
      for (var step = 1; step <= 10; step++) {
        await gesture.moveTo(Offset.lerp(start, end, step / 10)!);
        await t.pump(const Duration(milliseconds: 30));
      }
      await t.pump(const Duration(milliseconds: 350));
      await gesture.up();
      await t.pumpAndSettle();
      expect(layout.enabledVideoIds.first, second);
      await _tap(t, _key('visible_$first'));
      await t.pageBack();
      await t.pumpAndSettle();
      await s.setAppearance(s.appearance.withPreset(LayoutPreset.original));
      await t.pumpAndSettle();
      final persisted = LayoutSettings();
      await persisted.load();
      expect(persisted.enabledVideoSites.first.id, second);
      expect(persisted.enabledVideoIds, layout.enabledVideoIds);
      expect(persisted.liveSite?.id, other.id);
      expect(_key('open_$first'), findsNothing);
      await _stop(t);
    },
  );

  testWidgets(
    'a distant tag selected by search appears in both navigation layouts',
    (t) async {
      final (s, _) = await _start(t);
      final site = SourceCatalog.xnxx;
      final tag = site.directoryTags.last;
      _cache(site, site.directoryTags.first, count: 36);
      _cache(site, tag, count: 36);
      await _tap(t, _key('open_${site.id}'));
      expect(find.text('02:10'), findsOneWidget);
      await _tap(t, find.byTooltip('搜索标签'));
      await t.enterText(find.byType(TextField), 'nomatch-1234');
      await t.pump();
      expect(find.text('没有匹配的标签'), findsOneWidget);
      await t.enterText(find.byType(TextField), tag.id);
      await t.pumpAndSettle();
      await _tap(t, find.text(tag.label).last);
      expect(_key('tag_${tag.id}').hitTestable(), findsOneWidget);
      expect(find.text('示例 ${tag.label} 0'), findsOneWidget);
      final results = find.byType(VideoResults);
      final scrolling = t.state<ScrollableState>(
        find.descendant(of: results, matching: find.byType(Scrollable)),
      );
      scrolling.position.jumpTo(1020);
      await t.pumpAndSettle();
      final viewport = t.getRect(results);
      final firstVisible = find
          .byType(VideoCard)
          .evaluate()
          .firstWhere(
            (e) => t.getRect(find.byWidget(e.widget)).overlaps(viewport),
          );
      final anchor = (firstVisible.widget as VideoCard).item.title;
      expect(anchor, isNot(endsWith(' 0')));
      await _tap(t, find.byTooltip('切换图文列表'));
      expect(s.appearance.videos, VideoLayout.list);
      expect(find.text(anchor).hitTestable(), findsOneWidget);
      await _tap(t, find.byTooltip('切换视频网格'));
      expect(find.text(anchor).hitTestable(), findsOneWidget);
      await _tap(t, find.byTooltip('切换图文列表'));
      expect(find.text(anchor).hitTestable(), findsOneWidget);
      scrolling.position.jumpTo(0);
      await t.pumpAndSettle();
      expect(
        t.widget<VideoCard>(find.byType(VideoCard).first).layout,
        VideoLayout.list,
      );
      await s.setAppearance(s.appearance.copyWith(tags: TagLayout.sidebar));
      await t.pumpAndSettle();
      expect(
        t.widget<TagNavigation>(find.byType(TagNavigation)).horizontal,
        isFalse,
      );
      expect(_key('tag_${tag.id}').hitTestable(), findsOneWidget);
      await _tap(t, find.byTooltip('切换视频网格'));
      expect(s.appearance.tags, TagLayout.sidebar);
      expect(find.text('02:10'), findsOneWidget);
      await _stop(t);
    },
  );

  testWidgets(
    'compact specialist search keeps back action and supports clearing a long name',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 568);
      addTearDown(t.view.reset);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      String? query;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              child: const Text('进入'),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: SiteSearchBar(
                      title:
                          'extremely-long-subdomain-of-custom-channel.example.test',
                      controller: controller,
                      onSearch: (q) => query = q,
                      onPrivacy: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _tap(t, find.text('进入'));
      await t.enterText(find.byType(TextField), '山水');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      expect(query, '山水');
      await _tap(t, find.byTooltip('清空搜索'));
      expect(query, '');
      expect(controller.text, isEmpty);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('进入'), findsOneWidget);
    },
  );

  testWidgets(
    'small phone, large text, rotation and keyboard do not overflow the layouts',
    (t) async {
      final (s, _) = await _start(t, size: const Size(320, 568), scale: 1.8);
      expect(
        t.getTopLeft(_key('open_pornhub')).dy,
        lessThan(t.getTopLeft(_key('open_xvideos')).dy),
      );
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('外观与布局'));
      await _tap(t, find.text('分别调整布局'));
      for (final label in ['首页平台', '标签导航', '视频卡片']) {
        await t.ensureVisible(find.text(label));
        await t.pumpAndSettle();
      }
      await _tap(t, find.text('完成'));
      final site = SourceCatalog.xnxx;
      _cache(site, site.directoryTags.first, count: 42);
      await _tap(t, _key('open_${site.id}'));
      await _tap(t, find.byTooltip('搜索标签'));
      t.view.viewInsets = const FakeViewPadding(bottom: 268);
      await t.pumpAndSettle();
      expect(t.getBottomRight(find.byType(TextField)).dy, lessThan(300));
      t.view.viewInsets = const FakeViewPadding();
      await t.pumpAndSettle();
      Navigator.pop(t.element(find.byType(TextField)));
      await t.pumpAndSettle();
      for (final preset in LayoutPreset.values) {
        await s.setAppearance(s.appearance.withPreset(preset));
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(568, 320);
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(320, 568);
        await t.pumpAndSettle();
      }
      expect(t.takeException(), isNull);
      await _stop(t);
    },
  );
  testWidgets(
    'landscape keyboard keeps home, search and tag entry usable on both platforms',
    (t) async {
      await _start(t, size: const Size(568, 320), scale: 1.3);
      const keyboard = FakeViewPadding(bottom: 216);
      t.view.viewPadding = const FakeViewPadding(left: 22, right: 22);
      t.view.padding = const FakeViewPadding(left: 22, right: 22);
      await t.enterText(find.byType(TextField), '输入内容');
      t.view.viewInsets = keyboard;
      await t.pumpAndSettle();
      expect(
        t.getBottomRight(find.byType(TextField)).dy,
        lessThanOrEqualTo(104),
      );
      await _tap(t, find.byTooltip('清空搜索'));
      await _tap(t, find.byTooltip('搜索'));
      expect(
        t.getBottomRight(find.byType(TextField)).dy,
        lessThanOrEqualTo(104),
      );
      t.view.viewInsets = const FakeViewPadding();
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      final site = SourceCatalog.xnxx;
      _cache(site, site.directoryTags.first, count: 42);
      expect(find.byType(HomePage), findsOneWidget);
      await t.scrollUntilVisible(
        _key('open_${site.id}'),
        80,
        scrollable: find
            .descendant(
              of: find.byKey(const PageStorageKey('home_platforms')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await _tap(t, _key('open_${site.id}'));
      await _tap(t, find.byTooltip('搜索标签'));
      final field = _key('tag_search');
      await t.enterText(field, 'english');
      t.view.viewInsets = keyboard;
      await t.pumpAndSettle();
      expect(t.getBottomRight(field).dy, lessThanOrEqualTo(104));
      expect(t.widget<TextField>(field).controller!.text, 'english');
      await _tap(t, find.byTooltip('清空搜索'));
      expect(t.widget<TextField>(field).controller!.text, isEmpty);
      await _stop(t);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'grid, list and original keep custom covers, metadata and tap indices',
    (t) async {
      final s = AppSettings();
      int? opened;
      const items = [
        VideoItem(
          url: 'https://example.test/a',
          title: '第一集',
          score: '9.2分',
          badge: '全12集',
        ),
        VideoItem(
          url: 'https://example.test/b',
          title: '第二集',
          duration: '02:35',
        ),
      ];
      await t.pumpWidget(
        ChangeNotifierProvider.value(
          value: s,
          child: MaterialApp(
            home: Scaffold(
              body: VideoResults(
                items: items,
                onOpen: (i) => opened = i,
                portrait: true,
                coverBuilder: (item) =>
                    ColoredBox(key: ValueKey(item.url), color: Colors.teal),
                footer: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      for (final mode in VideoLayout.values) {
        await s.setAppearance(s.appearance.copyWith(videos: mode));
        await t.pumpAndSettle();
        expect(find.text('9.2分'), findsOneWidget);
        expect(find.text('全12集'), findsOneWidget);
        expect(find.text('02:35'), findsOneWidget);
        final thumb = _key(items.first.url);
        expect(t.getSize(thumb).height, greaterThan(t.getSize(thumb).width));
        await _tap(t, thumb);
        expect(opened, 0);
        await _tap(t, find.text('第二集'));
        expect(opened, 1);
      }
      await _stop(t);
    },
  );
  testWidgets(
    'a swipe removal can be restored on its own without resetting the home layout',
    (t) async {
      final (settings, layout) = await _start(t);
      final first = layout.enabledVideoIds.first;
      final hidden = layout.enabledVideoSites[2];
      await layout.setSiteHidden(hidden, true);
      await t.pumpAndSettle();
      await t.drag(_key('open_$first'), const Offset(-150, 0));
      await t.pumpAndSettle();
      await _tap(t, find.text('移除'));
      expect(_key('open_$first'), findsNothing);
      await _tap(t, find.text('管理'));
      await t.scrollUntilVisible(
        _key('visible_$first'),
        180,
        scrollable: find
            .descendant(
              of: find.byType(ReorderableListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await _tap(t, _key('visible_$first'));
      expect(layout.enabledVideoIds.last, first);
      expect(layout.isSiteHidden(hidden), isTrue);
      expect(settings.appearance.preset, LayoutPreset.cards);
      await _stop(t);
    },
  );

  testWidgets(
    'settings start compact and reveal one group without resetting preferences',
    (t) async {
      final (settings, layout) = await _start(t);
      await _tap(t, find.byTooltip('设置'));
      for (final title in ['外观与布局', '平台', '播放', '隐私']) {
        expect(find.text(title).hitTestable(), findsOneWidget);
      }
      for (final control in ['搜索样式', '管理平台', '画质', '清除痕迹并退出', '收起']) {
        expect(find.text(control), findsNothing);
      }
      final panel = find.byType(BottomSheet);
      final compactHeight = t.getSize(panel).height;
      expect(compactHeight, lessThan(600));
      await _tap(t, find.text('外观与布局'));
      expect(t.getSize(panel).height, greaterThan(compactHeight));
      await _tap(t, find.text('浅色'));
      await _tap(t, find.text('分组列表'));
      expect(find.text('浅色 · 分组列表'), findsOneWidget);
      await _tap(t, find.text('平台'));
      expect(find.text('搜索样式'), findsNothing);
      expect(find.text('管理平台'), findsOneWidget);
      final originalMirror = settings.manualMirrorEnabled;
      await _tap(t, find.text('长按卡片更换域名'));
      expect(settings.manualMirrorEnabled, !originalMirror);
      expect(find.text('添加网站'), findsOneWidget);
      final initialCount = layout.enabledVideoSites.length;
      await layout.addCustomUrl('https://fixture.test');
      await t.pumpAndSettle();
      expect(find.textContaining('${initialCount + 1} 个点播'), findsOneWidget);
      await _tap(t, find.byTooltip('删除'));
      await _tap(t, find.text('取消'));
      await _tap(t, find.text('一键恢复频道'));
      await _tap(t, find.text('取消'));
      expect(layout.customSites, hasLength(1));
      await _tap(t, find.text('播放'));
      expect(find.text('管理平台'), findsNothing);
      expect(find.text('画质'), findsOneWidget);
      final originalRotate = settings.autoRotate;
      await _tap(t, find.text('自动横屏'));
      expect(settings.autoRotate, !originalRotate);
      expect(find.text('卡顿自动降画质'), findsOneWidget);
      expect(find.text('激进预加载（实验）'), findsOneWidget);
      await _tap(t, find.text('收起'));
      expect(t.getSize(panel).height, closeTo(compactHeight, 1));
      expect(find.text('画质'), findsNothing);
      await _tap(t, find.text('隐私'));
      await _tap(t, find.text('清除痕迹并退出'));
      expect(find.text('清除痕迹？'), findsOneWidget);
      await _tap(t, find.text('取消'));
      await _tap(t, find.text('完成'));
      await _tap(t, find.byTooltip('设置'));
      expect(find.text('清除痕迹并退出'), findsNothing);
      expect(find.text('收起'), findsNothing);
      expect(find.text('浅色 · 分组列表'), findsOneWidget);
      await _tap(t, find.text('外观与布局'));
      expect(find.text('搜索样式'), findsOneWidget);
      await _tap(t, find.text('外观与布局'));
      expect(find.text('搜索样式'), findsNothing);
      final restored = AppSettings();
      await restored.load();
      expect(restored.appearance.preset, LayoutPreset.grouped);
      expect(restored.appearance.tone, AppTone.light);
      expect(restored.manualMirrorEnabled, !originalMirror);
      expect(restored.autoRotate, !originalRotate);
      await _stop(t);
    },
  );

  testWidgets(
    'iOS domain and player button settings stay available in collapsed groups',
    (t) async {
      await _start(t);
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('平台'));
      await _tap(t, find.text('黄果短剧域名'));
      expect(find.text('域名'), findsOneWidget);
      await _tap(t, find.text('取消'));
      await _tap(t, find.text('播放'));
      await _tap(t, find.text('按钮显示'));
      for (final label in ['站点页返回按钮', '搜索页返回按钮', '全屏按钮', '声音按钮']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('快进 45 秒按钮'), findsNothing);
      await _tap(t, find.text('收起'));
      expect(find.text('按钮显示'), findsNothing);
      await _stop(t);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'closing playback dismisses numeric input and keeps saved skip rules',
    (t) async {
      final (settings, _) = await _start(
        t,
        size: const Size(320, 568),
        scale: 1.6,
      );
      await _tap(t, find.byTooltip('设置'));
      await _tap(t, find.text('播放'));
      await _tap(t, find.text('跳过片头'));
      final fields = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      );
      await t.ensureVisible(fields.at(3));
      await t.pumpAndSettle();
      await t.enterText(fields.at(3), '18');
      t.view.viewInsets = const FakeViewPadding(bottom: 260);
      await t.pumpAndSettle();
      expect(settings.skipIntroTiers[1].$2, 18);
      await _tap(t, find.text('收起'));
      expect(fields, findsNothing);
      expect(t.testTextInput.isVisible, isFalse);
      t.view.viewInsets = const FakeViewPadding();
      t.view.physicalSize = const Size(568, 320);
      await t.pumpAndSettle();
      await _tap(t, find.text('播放'));
      await _tap(t, find.text('跳过片头'));
      expect(t.widget<TextField>(fields.at(3)).controller!.text, '18');
      await _tap(t, find.text('收起'));
      await _tap(t, find.text('隐私'));
      expect(find.text('清除痕迹并退出').hitTestable(), findsOneWidget);
      await _stop(t);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'player settings put playback first and keep expanding separate from enabling skip',
    (t) async {
      final (s, _) = await _start(t);
      var qualityChanges = 0;
      showPlayerSettingsSheet(
        t.element(find.byType(HomePage)),
        qualityHeights: [360, 720],
        onQualityChanged: () => qualityChanges++,
      );
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(find.text('播放')).dy,
        lessThan(t.getTopLeft(find.text('外观与布局')).dy),
      );
      expect(find.text('画质'), findsNothing);
      await _tap(t, find.text('播放'));
      await _tap(t, find.text('画质'));
      await _tap(t, find.text('720p'));
      expect(s.qualityCap, 720);
      expect(qualityChanges, 1);
      await _tap(t, find.text('画质'));
      final before = s.skipIntro;
      await _tap(t, find.text('跳过片头'));
      expect(s.skipIntro, before);
      final fields = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(8));
      await t.enterText(fields.at(2), '1,5');
      await t.pumpAndSettle();
      expect(s.skipIntroTiers[1].$1, 90);
      await _tap(t, find.bySemanticsLabel('启用跳过片头'));
      expect(s.skipIntro, !before);
      expect(find.text('收起规则'), findsOneWidget);
      await _tap(t, find.text('收起规则'));
      expect(fields, findsNothing);
      await _tap(t, find.text('完成'));
      final reloaded = AppSettings();
      await reloaded.load();
      expect(reloaded.skipIntroTiers[1].$1, 90);
      expect(reloaded.skipIntro, !before);
      expect(reloaded.qualityCap, 720);
      await _stop(t);
    },
  );
}
