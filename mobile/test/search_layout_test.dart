import 'dart:async';

import 'package:epickle/app_theme.dart';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/home_page.dart';
import 'package:epickle/screens/search_feed_screen.dart';
import 'package:epickle/screens/search_screen.dart';
import 'package:epickle/screens/video_feed_screen.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/appearance.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/translator.dart';
import 'package:epickle/widgets/global_search_field.dart';
import 'package:epickle/widgets/video_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Sites extends LayoutSettings {
  @override
  final List<SiteDef> enabledLiveSites;

  _Sites(int count, [this.enabledLiveSites = const []])
    : enabledVideoSites = [
        for (var i = 0; i < count; i++)
          SiteDef(
            id: 's$i',
            name: i == 3 ? 'very-long-platform-name.example.test' : '平台$i',
            kind: SiteKind.video,
            tags: const [],
            color: 0xff0066dd,
            letter: '$i',
          ),
      ];

  @override
  final List<SiteDef> enabledVideoSites;
}

class _Translator extends Fake implements Translator {
  @override
  bool containsChinese(String text) => false;
}

typedef _Request = (String, String, int);

List<VideoItem> _items(String site, String query, {int count = 20}) =>
    List.generate(
      count,
      (i) => VideoItem(
        url: 'https://example.test/$site/$query/$i',
        title: '$site $query $i',
        duration: '02:10',
      ),
    );

class _Search extends Fake implements GenericSiteApi {
  final requests = <_Request>[];
  Future<List<VideoItem>> Function(_Request)? response;
  @override
  Future<List<VideoItem>> search(
    SiteDef site,
    String query, {
    int page = 1,
  }) async {
    final request = (site.id, query, page);
    requests.add(request);
    if (response != null) return response!(request);
    return page == 1 ? _items(site.id, query) : [];
  }
}

class _Routes extends NavigatorObserver {
  late MaterialPageRoute<dynamic> last;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is MaterialPageRoute) last = route;
  }
}

Finder _key(String value) => find.byKey(ValueKey(value));
final _input = find.byType(TextField);

Future<void> _start(
  WidgetTester t,
  _Search api, {
  int sites = 2,
  List<SiteDef> live = const [],
  AppSettings? settings,
  String? query = 'coast',
  _Routes? routes,
  bool home = false,
  Size size = const Size(393, 852),
  double scale = 1,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings ?? AppSettings()),
        ChangeNotifierProvider<LayoutSettings>(
          create: (_) => _Sites(sites, live),
        ),
        Provider<GenericSiteApi>.value(value: api),
        Provider<Translator>.value(value: _Translator()),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        navigatorObservers: [if (routes != null) routes],
        home: home ? const HomePage() : SearchScreen(initialQuery: query),
      ),
    ),
  );
  await t.pump();
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.tap(target);
  await t.pumpAndSettle();
}

ScrollableState _list(WidgetTester t) => t.state<ScrollableState>(
  find.descendant(
    of: find.byType(VideoResults),
    matching: find.byType(Scrollable),
  ),
);

Finder _strip(String site) => find.descendant(
  of: _key('search_section_$site'),
  matching: find.byType(PageView),
);

Future<void> _swipe(
  WidgetTester t,
  String site, {
  bool previous = false,
}) async {
  final view = _strip(site);
  final fraction = t.widget<PageView>(view).controller!.viewportFraction;
  final stride = t.getSize(view).width * fraction;
  await t.timedDrag(
    view,
    Offset((previous ? .8 : -.8) * stride, 0),
    const Duration(milliseconds: 350),
  );
  await t.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'search choice persists separately and missing fields use unified search',
    () async {
      for (final stored in [
        '{"tone":"blue","tags":"sidebar"}',
        '{"search":"unknown"}',
      ]) {
        expect(Appearance.decode(stored).search, SearchLayout.unified);
      }
      final settings = AppSettings();
      await settings.setAppearance(
        const Appearance(
          search: SearchLayout.original,
          tone: AppTone.orange,
        ).withPreset(LayoutPreset.grouped),
      );
      final restored = AppSettings();
      await restored.load();
      expect(restored.appearance.search, SearchLayout.original);
      expect(restored.appearance.preset, LayoutPreset.grouped);
      expect(restored.appearance.tone, AppTone.orange);
      expect(
        restored.appearance.copyWith(search: SearchLayout.unified).preset,
        LayoutPreset.grouped,
      );
    },
  );

  testWidgets(
    'home and results share the field, submit action and last submitted text',
    (t) async {
      final api = _Search();
      await _start(t, api, home: true);
      await t.pumpAndSettle();
      final surface = _key('global_search_surface');
      final material = t.widget<Material>(surface);
      await t.enterText(_input, '  coast  ');
      await t.pump();
      await _tap(t, _key('submit_search'));
      expect(t.widget<Material>(surface).color, material.color);
      expect(t.getTopLeft(surface).dy, lessThan(80));
      expect(t.getSize(_key('submit_search')).height, greaterThanOrEqualTo(44));
      expect(api.requests, [('s0', 'coast', 1), ('s1', 'coast', 1)]);
      expect(find.text('s0 coast 0'), findsOneWidget);
      expect(find.text('s1 coast 0'), findsOneWidget);
      expect(find.byType(VideoCard), findsNWidgets(4));
      await t.enterText(_input, 'river');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      expect(find.text('s1 river 0'), findsOneWidget);
      expect(find.text('s1 coast 0'), findsNothing);
      expect(api.requests.length, 4);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_input).controller!.text, 'river');
      expect(t.widget<TextField>(_input).focusNode!.hasFocus, isFalse);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 2));
    },
  );

  testWidgets('a new query retires queued work before it reaches the network', (
    t,
  ) async {
    final api = _Search();
    final pending = Completer<List<VideoItem>>();
    api.response = (r) async =>
        r.$2 == 'coast' ? pending.future : _items(r.$1, r.$2, count: 2);
    await _start(t, api, sites: 14);
    expect(api.requests, hasLength(6));
    await t.enterText(_input, 'sunrise');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(api.requests.where((r) => r.$2 == 'sunrise'), hasLength(14));
    pending.complete(_items('s0', 'old'));
    await t.pumpAndSettle();
    expect(api.requests.where((r) => r.$2 == 'coast'), hasLength(6));
    expect(find.text('s0 sunrise 0'), findsOneWidget);
    expect(find.text('s0 old 0'), findsNothing);
  });

  testWidgets(
    'player joins an in-flight grid page and receives its full delta',
    (t) async {
      final api = _Search();
      final routes = _Routes();
      final second = Completer<List<VideoItem>>();
      api.response = (r) async =>
          r.$3 == 1 ? _items(r.$1, r.$2, count: 2) : second.future;
      await _start(t, api, routes: routes);
      await t.pumpAndSettle();
      await _tap(t, _key('search_group_s0'));
      await t.tap(find.text('加载更多'));
      await t.pump();
      await t.tap(find.text('s0 coast 0'));
      final player =
          routes.last.builder(t.element(find.byType(SearchScreen)))
              as SearchFeedScreen;
      final next = player.onLoadMore!();
      second.complete(_items('s0', 'more', count: 3));
      expect((await next).map((i) => i.title), [
        's0 more 0',
        's0 more 1',
        's0 more 2',
      ]);
      expect(api.requests.where((r) => r.$3 == 2), hasLength(1));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('live results show a badge and open only the matching rooms', (
    t,
  ) async {
    final api = _Search();
    final routes = _Routes();
    api.response = (r) async => _items(r.$1, r.$2, count: 3);
    await _start(
      t,
      api,
      sites: 1,
      live: [SourceCatalog.stripchat],
      routes: routes,
    );
    await t.pumpAndSettle();
    expect(api.requests, [('s0', 'coast', 1), ('stripchat', 'coast', 1)]);
    expect(find.text('直播'), findsWidgets);
    await _swipe(t, 'stripchat');
    await t.tap(find.text('stripchat coast 2'));
    final feed =
        routes.last.builder(t.element(find.byType(SearchScreen)))
            as VideoFeedScreen;
    expect(feed.site?.id, 'stripchat');
    expect(feed.initialItemsOnly, isTrue);
    expect(feed.autoStart, isTrue);
    expect(feed.initialIndex, 2);
    expect(feed.initialItems, hasLength(3));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'overview swipes one card at a time and opens the last result in the full feed',
    (t) async {
      final api = _Search();
      final routes = _Routes();
      api.response = (r) async => _items(r.$1, r.$2, count: 5);
      await _start(t, api, routes: routes);
      await t.pumpAndSettle();
      expect(find.text('5 条'), findsNWidgets(2));
      expect(find.text('s0 coast 2').hitTestable(), findsNothing);
      for (final first in [1, 2, 3]) {
        await _swipe(t, 's0');
        expect(find.text('s0 coast $first').hitTestable(), findsOneWidget);
        expect(
          find.text('s0 coast ${first + 1}').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('s1 coast 0').hitTestable(), findsOneWidget);
      }
      await _swipe(t, 's0');
      expect(find.text('s0 coast 4').hitTestable(), findsOneWidget);
      await _swipe(t, 's0', previous: true);
      expect(find.text('s0 coast 2').hitTestable(), findsOneWidget);
      await _swipe(t, 's0');
      expect(api.requests.length, 2);
      await t.tap(find.text('s0 coast 4'));
      final player =
          routes.last.builder(t.element(find.byType(SearchScreen)))
              as SearchFeedScreen;
      expect(player.site?.id, 's0');
      expect(player.items.length, 5);
      expect(player.initialIndex, 4);
      expect(player.items[4].title, 's0 coast 4');
      await t.pumpWidget(const SizedBox.shrink());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  for (final layout in [VideoLayout.list, VideoLayout.original]) {
    testWidgets('$layout swipes paired rows including an odd last video', (
      t,
    ) async {
      final api = _Search();
      api.response = (r) async =>
          _items(r.$1, r.$2, count: r.$1 == 's0' ? 5 : 1);
      final settings = AppSettings();
      await settings.setAppearance(
        settings.appearance.copyWith(videos: layout),
      );
      await _start(t, api, settings: settings);
      await t.pumpAndSettle();
      expect(find.text('s0 coast 0').hitTestable(), findsOneWidget);
      expect(find.text('s0 coast 1').hitTestable(), findsOneWidget);
      final other = t.getTopLeft(_key('search_group_s1'));
      await _swipe(t, 's0');
      expect(find.text('s0 coast 2').hitTestable(), findsOneWidget);
      expect(find.text('s0 coast 3').hitTestable(), findsOneWidget);
      await _swipe(t, 's0');
      expect(find.text('s0 coast 4').hitTestable(), findsOneWidget);
      expect(find.text('s0 coast 5'), findsNothing);
      expect(t.getTopLeft(_key('search_group_s1')), other);
      expect(find.text('s1 coast 0'), findsOneWidget);
      expect(api.requests.length, 2);
    });
  }

  testWidgets(
    'a short group stays still until more results load in the full list',
    (t) async {
      final api = _Search();
      api.response = (r) async => r.$3 == 1
          ? _items(r.$1, r.$2, count: 2)
          : _items(r.$1, 'more', count: 3);
      await _start(t, api);
      await t.pumpAndSettle();
      await _swipe(t, 's0');
      expect(find.text('s0 coast 0').hitTestable(), findsOneWidget);
      expect(find.text('2 条'), findsNWidgets(2));
      expect(find.byType(RawScrollbar), findsNothing);
      await _tap(t, _key('search_group_s0'));
      await _tap(t, find.text('加载更多'));
      await _tap(t, _key('search_filter_all'));
      expect(find.text('5 条'), findsOneWidget);
      expect(find.text('2 条'), findsOneWidget);
      expect(find.byType(RawScrollbar), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        await _swipe(t, 's0');
      }
      expect(find.text('s0 more 2').hitTestable(), findsOneWidget);
      expect(api.requests, [
        ('s0', 'coast', 1),
        ('s1', 'coast', 1),
        ('s0', 'coast', 2),
      ]);
    },
  );

  testWidgets(
    'rotating a partially scrolled grid keeps the first visible video',
    (t) async {
      final api = _Search();
      await _start(t, api);
      await t.pumpAndSettle();
      await _swipe(t, 's0');
      await _swipe(t, 's0');
      t.view.physicalSize = const Size(852, 393);
      t.view.padding = const FakeViewPadding(left: 44, right: 44, bottom: 21);
      await t.pumpAndSettle();
      expect(
        t.widget<PageView>(_strip('s0')).controller!.viewportFraction,
        .25,
      );
      expect(find.text('s0 coast 2').hitTestable(), findsOneWidget);
      expect(find.text('s0 coast 5').hitTestable(), findsOneWidget);
      await _swipe(t, 's0');
      t.view.physicalSize = const Size(393, 852);
      t.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      await t.pumpAndSettle();
      expect(find.text('s0 coast 3').hitTestable(), findsOneWidget);
      expect(find.text('s0 coast 4').hitTestable(), findsOneWidget);
      expect(find.text('s1 coast 0').hitTestable(), findsOneWidget);
      expect(api.requests.length, 2);
    },
  );

  testWidgets(
    'horizontal positions survive vertical recycling and separate platform lists',
    (t) async {
      final api = _Search();
      api.response = (r) async => _items(r.$1, r.$2, count: 200);
      await _start(t, api, sites: 12);
      await t.pumpAndSettle();
      expect(find.byType(VideoCard).evaluate().length, lessThan(25));
      await _swipe(t, 's0');
      await _swipe(t, 's0');
      await _swipe(t, 's1');
      expect(find.text('s0 coast 3').hitTestable(), findsOneWidget);
      expect(find.text('s1 coast 2').hitTestable(), findsOneWidget);
      await t.drag(_strip('s1'), const Offset(0, -260));
      await t.pumpAndSettle();
      final overview = t
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byKey(const PageStorageKey('search_overview')),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(overview.pixels, greaterThan(100));
      overview.jumpTo(overview.maxScrollExtent);
      await t.pumpAndSettle();
      expect(_strip('s0'), findsNothing);
      overview.jumpTo(0);
      await t.pumpAndSettle();
      expect(find.text('s0 coast 3').hitTestable(), findsOneWidget);
      expect(find.text('s1 coast 2').hitTestable(), findsOneWidget);
      await _tap(t, _key('search_group_s0'));
      expect(_list(t).position.pixels, 0);
      _list(t).position.jumpTo(640);
      await t.pumpAndSettle();
      await _tap(t, _key('search_filter_all'));
      expect(find.text('s0 coast 3').hitTestable(), findsOneWidget);
      await _tap(t, _key('search_group_s0'));
      expect(_list(t).position.pixels, closeTo(640, 1));
      await _tap(t, _key('search_filter_all'));
      final controller = t.widget<PageView>(_strip('s0')).controller!;
      controller.jumpToPage(198);
      await t.pumpAndSettle();
      expect(find.text('s0 coast 199').hitTestable(), findsOneWidget);
      expect(find.byType(VideoCard).evaluate().length, lessThan(25));
      expect(api.requests.length, 12);
      await t.enterText(_input, 'river');
      await _tap(t, _key('submit_search'));
      expect(find.text('s0 river 0').hitTestable(), findsOneWidget);
      expect(find.text('s1 river 0').hitTestable(), findsOneWidget);
      expect(api.requests.length, 24);
    },
  );

  testWidgets(
    'duplicate submissions and clearing cannot resurrect stale results',
    (t) async {
      final api = _Search();
      final delayed = Completer<List<VideoItem>>();
      api.response = (req) async =>
          req.$2 == 'coast' ? delayed.future : _items(req.$1, req.$2);
      await _start(t, api);
      await t.tap(_key('submit_search'));
      await t.pump();
      expect(api.requests.length, 2);
      await t.tap(find.byTooltip('清空搜索'));
      await t.pump();
      expect(find.text('搜索视频'), findsOneWidget);
      expect(t.widget<TextField>(_input).focusNode!.hasFocus, isTrue);
      await t.enterText(_input, 'river');
      await _tap(t, _key('submit_search'));
      delayed.complete(_items('old', 'coast'));
      await t.pumpAndSettle();
      expect(api.requests.length, 4);
      expect(find.text('old coast 0'), findsNothing);
      expect(find.text('s0 river 0'), findsOneWidget);
    },
  );

  testWidgets(
    'overview retries only failed platforms and routes the full matching feed',
    (t) async {
      final api = _Search();
      final routes = _Routes();
      var failed = true;
      api.response = (req) async {
        if (req.$1 == 's0' && failed) throw StateError('offline');
        return _items(req.$1, req.$2);
      };
      await _start(t, api, routes: routes);
      await t.pumpAndSettle();
      expect(find.text('s1 coast 0'), findsOneWidget);
      failed = false;
      await _tap(t, find.text('重试失败的平台（1）'));
      expect(api.requests, [
        ('s0', 'coast', 1),
        ('s1', 'coast', 1),
        ('s0', 'coast', 1),
      ]);
      expect(
        t.getTopLeft(_key('search_group_s1')).dy,
        lessThan(t.getTopLeft(_key('search_group_s0')).dy),
      );
      await t.tap(find.text('s0 coast 1'));
      final player =
          routes.last.builder(t.element(find.byType(SearchScreen)))
              as SearchFeedScreen;
      expect(player.site?.id, 's0');
      expect(player.items.length, 20);
      expect(player.initialIndex, 1);
      expect(player.items[1].title, 's0 coast 1');
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('no enabled sites gives setup guidance and sends no requests', (
    t,
  ) async {
    final api = _Search();
    await _start(t, api, sites: 0);
    await t.pumpAndSettle();
    expect(find.text('暂无可搜索的平台'), findsOneWidget);
    expect(find.textContaining('管理平台'), findsOneWidget);
    expect(api.requests, isEmpty);
  });

  testWidgets(
    'failed, empty and successful searches have distinct recovery states',
    (t) async {
      final api = _Search();
      api.response = (_) async => throw StateError('offline');
      await _start(t, api);
      await t.pumpAndSettle();
      expect(find.text('暂时无法获取结果'), findsOneWidget);
      api.response = (_) async => [];
      await _tap(t, find.text('重试失败的平台（2）'));
      expect(api.requests.length, 4);
      expect(find.text('没有找到相关视频'), findsOneWidget);
      expect(find.textContaining('重试失败的平台'), findsNothing);
      api.response = null;
      await t.enterText(_input, 'river');
      await _tap(t, _key('submit_search'));
      expect(find.text('s0 river 0'), findsOneWidget);
      expect(find.text('没有找到相关视频'), findsNothing);
    },
  );

  testWidgets(
    'platform picker reveals a distant selection and retains separate offsets',
    (t) async {
      final api = _Search();
      await _start(t, api, sites: 12);
      await t.pumpAndSettle();
      await _tap(t, find.byTooltip('选择平台'));
      final option = _key('pick_search_s11');
      await t.scrollUntilVisible(
        option,
        150,
        scrollable: find.byType(Scrollable).last,
      );
      await t.pumpAndSettle();
      await _tap(t, option.hitTestable());
      expect(_key('search_filter_s11').hitTestable(), findsOneWidget);
      expect(find.text('s11 coast 0'), findsOneWidget);
      _list(t).position.jumpTo(480);
      await t.pumpAndSettle();
      await _tap(t, _key('search_filter_all'));
      expect(_key('search_group_s0'), findsOneWidget);
      await _tap(t, _key('search_group_s0'));
      expect(_list(t).position.pixels, 0);
      await _tap(t, find.byTooltip('选择平台'));
      await t.scrollUntilVisible(
        option,
        150,
        scrollable: find.byType(Scrollable).last,
      );
      await t.pumpAndSettle();
      await _tap(t, option.hitTestable());
      expect(_list(t).position.pixels, closeTo(480, 1));
      expect(api.requests.length, 12);
      await t.enterText(_input, 'mountain');
      await _tap(t, _key('submit_search'));
      expect(_list(t).position.pixels, 0);
    },
  );

  testWidgets(
    'load-more errors leave results in place and retry the same page',
    (t) async {
      final api = _Search();
      var retried = false;
      api.response = (request) async {
        if (request.$3 == 1) return _items(request.$1, request.$2);
        if (!retried) throw StateError('offline');
        return _items(request.$1, 'more', count: 2);
      };
      await _start(t, api, sites: 1);
      await t.pumpAndSettle();
      _list(t).position.jumpTo(_list(t).position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(find.text('s0 coast 19'), findsOneWidget);
      expect(api.requests.length, 2);
      retried = true;
      await _tap(t, find.text('重试加载'));
      expect(api.requests.last, ('s0', 'coast', 2));
      expect(api.requests.length, 3);
      expect(find.text('s0 more 0'), findsOneWidget);
    },
  );

  testWidgets(
    'old search can be restored without touching another preference',
    (t) async {
      final settings = AppSettings();
      final api = _Search();
      await _start(t, api, settings: settings);
      await t.pumpAndSettle();
      expect(find.byType(GlobalSearchField), findsOneWidget);
      await settings.setAppearance(
        settings.appearance.copyWith(search: SearchLayout.original),
      );
      await t.pumpAndSettle();
      expect(find.byType(GlobalSearchField), findsNothing);
      expect(_key('compact_site_selector'), findsOneWidget);
      expect(find.text('s0 coast 0'), findsOneWidget);
      expect(api.requests.length, 2);
      expect(settings.appearance.preset, LayoutPreset.cards);
      _list(t).position.jumpTo(480);
      await t.pumpAndSettle();
      await t.enterText(_input, 'river');
      await _tap(t, find.byTooltip('搜索'));
      expect(_list(t).position.pixels, 0);
      expect(find.text('s0 river 0'), findsOneWidget);
    },
  );

  testWidgets(
    'narrow phone, keyboard, large type, and rotation keep search accessible',
    (t) async {
      final api = _Search();
      final settings = AppSettings();
      await _start(
        t,
        api,
        home: true,
        sites: 5,
        settings: settings,
        size: const Size(320, 568),
        scale: 2,
      );
      await t.enterText(_input, 'coast');
      await _tap(t, _key('submit_search'));
      for (final layout in VideoLayout.values) {
        await settings.setAppearance(
          settings.appearance.copyWith(videos: layout),
        );
        await t.pumpAndSettle();
        expect(find.byType(VideoCard), findsWidgets);
        t.view.physicalSize = const Size(568, 320);
        t.view.padding = const FakeViewPadding(left: 22, right: 22);
        await t.enterText(
          _input,
          'search for a very long phrase with large text',
        );
        t.view.viewInsets = const FakeViewPadding(bottom: 216);
        await t.pumpAndSettle();
        expect(t.getBottomRight(_input).dy, lessThanOrEqualTo(104));
        t.view.viewInsets = const FakeViewPadding();
        t.view.padding = const FakeViewPadding();
        t.view.physicalSize = const Size(320, 568);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 2));
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
