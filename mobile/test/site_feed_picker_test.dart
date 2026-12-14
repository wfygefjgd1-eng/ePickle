import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/site_feed_page.dart';
import 'package:epickle/services/feed_list_cache.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/services/mirror_ranker.dart';
import 'package:epickle/services/mitao_api.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:epickle/widgets/video_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('all built-in directories have unique keys and readable labels', () {
    for (final site in SourceCatalog.all) {
      final tags = site.directoryTags;
      expect(tags, isNotEmpty, reason: site.id);
      expect(
        tags.map((tag) => tag.id).toSet(),
        hasLength(tags.length),
        reason: site.id,
      );
      expect(tags.every((tag) => tag.label.trim().isNotEmpty), isTrue);
    }
  });
  testWidgets(
    'directory consumes first-page prewarm and continues with page two',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FeedListCache.clearAll();
      final site = SourceCatalog.xnxx;
      final tag = site.directoryTags.first;
      final items = List.generate(
        40,
        (i) => VideoItem(
          url: 'https://fixture.test/video/$i',
          title: 'Cached item $i',
        ),
      );
      final key = 'directory_${site.id}_${tag.id}';
      FeedListCache.put(
        key,
        FeedListSnapshot(
          items: items,
          seen: items.map((item) => item.viewkey).toSet(),
          index: 0,
          sourcePage: 1,
        ),
      );
      final api = _DirectoryApi();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<GenericSiteApi>.value(value: api),
            Provider(create: (_) => PhubApi()),
            Provider(create: (_) => XvideosApi()),
            Provider(create: (_) => MitaoApi()),
            Provider(create: (_) => HuangGuoApi()),
          ],
          child: MaterialApp(home: SiteFeedPage(site: site)),
        ),
      );
      await tester.pump();
      expect(find.text('Cached item 0'), findsOneWidget);
      expect(api.pages, isEmpty);
      expect(FeedListCache.take(key), isNull);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(VideoResults),
          matching: find.byType(Scrollable),
        ),
      );
      scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(api.pages, [2]);
      await tester.pumpWidget(const SizedBox.shrink());
      FeedListCache.clearAll();
    },
  );
  testWidgets(
    'source entry opens category directory without bottom navigation; mirror picker remains available',
    (WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      MirrorRanker.instance.reset();
      await MirrorRanker.instance.load();
      final site = SourceCatalog.xvideos;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider(create: (_) => GenericSiteApi()),
            Provider(create: (_) => PhubApi()),
            Provider(create: (_) => XvideosApi()),
            Provider(create: (_) => MitaoApi()),
            Provider(create: (_) => HuangGuoApi()),
          ],
          child: MaterialApp(home: SiteFeedPage(site: site)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(NavigationDestination), findsNothing);
      expect(find.text(site.directoryTags.first.label), findsWidgets);
      await tester.tap(find.byTooltip('搜索标签'));
      await tester.pump(const Duration(milliseconds: 450));
      await tester.enterText(
        find.byType(TextField),
        site.directoryTags.last.label,
      );
      await tester.pump();
      expect(find.text(site.directoryTags.last.label), findsWidgets);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('切换域名'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('自动优选（最快镜像）'), findsOneWidget);
      for (final base in site.mirrors) {
        expect(find.text(Uri.parse(base).host), findsWidgets);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    },
  );
}

class _DirectoryApi extends GenericSiteApi {
  final pages = <int>[];
  @override
  Future<List<VideoItem>> fetchFeed(
    SiteDef site, {
    String tagId = 'hot',
    int page = 1,
    int limit = 40,
    Set<String>? exclude,
  }) async {
    pages.add(page);
    return [];
  }
}
