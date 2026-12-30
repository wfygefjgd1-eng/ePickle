import 'dart:async';

import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/search_feed_screen.dart';
import 'package:epickle/screens/site_tag_directory_page.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/services/mitao_api.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/translator.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:epickle/widgets/video_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

const _site = SiteDef(
  id: 'directory_fixture',
  name: 'Test',
  kind: SiteKind.video,
  tags: [],
  color: 0xff0066dd,
  letter: 'T',
  directoryTags: [
    SiteTag(id: 'first', label: '第一组'),
    SiteTag(id: 'next', label: '第二组'),
  ],
);

List<VideoItem> _items(String tag, int length) => List.generate(
  length,
  (i) => VideoItem(url: 'https://example.test/$tag/$i', title: '$tag $i'),
);

class _Api extends Fake implements GenericSiteApi {
  final calls = <(String, int)>[];
  Future<List<VideoItem>> Function(String, int)? reply;
  @override
  Future<List<VideoItem>> fetchFeed(
    SiteDef site, {
    String tagId = 'hot',
    int page = 1,
    int limit = 40,
    Set<String>? exclude,
  }) async {
    calls.add((tagId, page));
    return reply?.call(tagId, page) ?? Future.value(_items(tagId, 60));
  }
}

class _Routes extends NavigatorObserver {
  late MaterialPageRoute<dynamic> last;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is MaterialPageRoute) last = route;
  }
}

class _Translator extends Fake implements Translator {
  final titles = <String>[];
  final first = Completer<String>();
  @override
  Future<String> visibleTitleToZh(
    String title, {
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent()) return title;
    titles.add(title);
    if (title == 'first 0') return first.future;
    return '中文$title';
  }
}

Future<void> _open(
  WidgetTester t,
  _Api api, {
  _Translator? translator,
  _Routes? routes,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(393, 852);
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AppSettings()),
        Provider<GenericSiteApi>.value(value: api),
        Provider(create: (_) => PhubApi()),
        Provider(create: (_) => XvideosApi()),
        Provider(create: (_) => HuangGuoApi()),
        Provider(create: (_) => MitaoApi()),
        if (translator != null) Provider<Translator>.value(value: translator),
      ],
      child: MaterialApp(
        navigatorObservers: [if (routes != null) routes],
        home: const SiteTagDirectoryPage(site: _site),
      ),
    ),
  );
  await t.pump();
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'translate built cards independently and ignore a late prior tag',
    (t) async {
      final api = _Api();
      final translator = _Translator();
      await _open(t, api, translator: translator);
      expect(translator.titles, isNotEmpty);
      expect(translator.titles.length, lessThan(60));
      expect(find.text('first 0'), findsOneWidget);
      expect(find.text('中文first 1'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('tag_next')));
      await t.pumpAndSettle();
      translator.first.complete('旧请求');
      await t.pumpAndSettle();
      expect(find.text('旧请求'), findsNothing);
      expect(find.text('中文next 0'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed next page waits for an explicit retry and keeps the grid',
    (t) async {
      final api = _Api();
      var failed = false;
      api.reply = (tag, page) async {
        if (page == 1) return _items(tag, 2);
        if (!failed) {
          failed = true;
          throw StateError('offline');
        }
        return _items('added', 2);
      };
      await _open(t, api);
      if (!failed) {
        await t.tap(find.text('加载更多'));
        await t.pumpAndSettle();
      }
      expect(find.text('重试加载'), findsOneWidget);
      expect(find.text('first 0'), findsOneWidget);
      await t.drag(find.byType(VideoResults), const Offset(0, -200));
      await t.pumpAndSettle();
      expect(api.calls.where((v) => v.$2 == 2), hasLength(1));
      await t.tap(find.text('重试加载'));
      await t.pumpAndSettle();
      expect(api.calls.where((v) => v.$2 == 2), hasLength(2));
      expect(find.text('added 0'), findsOneWidget);
    },
  );

  testWidgets('the feed joins a directory request already in flight', (
    t,
  ) async {
    final api = _Api();
    final routes = _Routes();
    final next = Completer<List<VideoItem>>();
    api.reply = (tag, page) async => page == 1 ? _items(tag, 2) : next.future;
    await _open(t, api, routes: routes);
    await t.tap(find.text('加载更多'));
    await t.pump();
    await t.tap(find.text('first 0'));
    final player =
        routes.last.builder(t.element(find.byType(SiteTagDirectoryPage)))
            as SearchFeedScreen;
    final pending = player.onLoadMore!();
    next.complete(_items('added', 3));
    expect((await pending).map((r) => r.title), [
      'added 0',
      'added 1',
      'added 2',
    ]);
    expect(api.calls.where((call) => call.$2 == 2), hasLength(1));
    await t.pumpWidget(const SizedBox.shrink());
  });
}
