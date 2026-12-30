import 'dart:async';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/home_page.dart';
import 'package:epickle/services/app_route_observer.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/feed_list_cache.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/media_prewarm.dart';
import 'package:epickle/services/mitao_api.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Layout extends LayoutSettings {
  final sites = List.generate(
    12,
    (index) => SiteDef(
      id: 'demo$index',
      name: 'Sample$index',
      color: 0xff6666ff,
      letter: 'S',
      tags: const [SiteTag(id: 'hot', label: '热门')],
      directoryTags: const [SiteTag(id: 'hot', label: '热门')],
      kind: SiteKind.video,
      mirrors: ['https://$index.example.org'],
    ),
  );
  @override
  List<SiteDef> get enabledVideoSites => sites;
  @override
  List<SiteDef> get enabledLiveSites => [];
}

class _Api extends GenericSiteApi {
  final lists = <String>[];
  final details = <String>[];
  final release = Completer<void>();
  @override
  Future<List<VideoItem>> fetchFeed(
    SiteDef site, {
    String tagId = 'hot',
    int page = 1,
    int limit = 40,
    Set<String>? exclude,
  }) async {
    lists.add(site.id);
    await release.future;
    return List.generate(
      15,
      (i) => VideoItem(
        url: '${site.primaryHost}/$i',
        title: '测试视频$i',
        duration: '01:00',
      ),
    );
  }

  @override
  Future<VideoDetail> getVideoDetail(
    SiteDef site,
    String url, {
    int outDecodeDepth = 0,
  }) async {
    details.add(url);
    throw StateError('No media needed in this test');
  }
}

void main() {
  for (final scenario in [
    'disable',
    'navigate',
    'background',
    'idle',
    'normal',
  ]) {
    testWidgets('launch prefetch $scenario', (t) async {
      SharedPreferences.setMockInitialValues({});
      FeedListCache.clearAll();
      final settings = AppSettings();
      if (scenario == 'normal') await settings.setAggressivePrewarm(false);
      final api = _Api();
      final layout = _Layout();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider<LayoutSettings>.value(value: layout),
            Provider<GenericSiteApi>.value(value: api),
            Provider(create: (_) => PhubApi()),
            Provider(create: (_) => MitaoApi()),
            Provider(create: (_) => XvideosApi()),
            Provider(create: (_) => HuangGuoApi()),
          ],
          child: MaterialApp(
            navigatorObservers: [appRouteObserver],
            home: const HomePage(),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 650));
      final burst = api.lists.length;
      if (scenario == 'navigate') {
        await t.tap(find.text('Sample0').first);
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
      } else if (scenario == 'disable') {
        await settings.setAggressivePrewarm(false);
      } else if (scenario == 'background') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      }
      api.release.complete();
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));
      final requests = api.lists.where((s) => s == 'demo0').length;
      expect(burst, 4);
      expect(
        requests,
        1,
        reason: 'Opening a warming card joins its first page',
      );
      final idle = scenario == 'idle' || scenario == 'normal';
      expect(api.lists, layout.sites.take(idle ? 12 : 4).map((s) => s.id));
      expect(
        api.details.length,
        scenario == 'idle'
            ? 16
            : scenario == 'normal'
            ? 4
            : 0,
      );
      if (scenario == 'navigate') {
        expect(find.text('测试视频0'), findsWidgets);
        expect(FeedListCache.take('directory_demo0_hot'), isNull);
      }
      await t.pumpWidget(const SizedBox.shrink());
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      MediaPrewarm.instance.setEnabled(false);
      FeedListCache.clearAll();
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull);
    });
  }
}
