import 'dart:async';

import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/search_screen.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:epickle/services/langmei_api.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/translator.dart';
import 'package:epickle/widgets/video_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Layout extends LayoutSettings {
  @override
  List<SiteDef> get enabledLiveSites => const [];

  @override
  List<SiteDef> get enabledVideoSites => [
    SiteDef.customFromUrl('https://fixture.test', parserId: 'langmei'),
    SourceCatalog.pornhub,
  ];
}

class _KvsLayout extends _Layout {
  @override
  List<SiteDef> get enabledVideoSites => [SourceCatalog.ro85];
}

class _Translator extends Fake implements Translator {
  final translation = Completer<String>();
  @override
  bool containsChinese(String text) => true;
  @override
  Future<String> zhToEn(String text) => translation.future;
}

class _English extends Fake implements PhubApi {
  final queries = <String>[];
  @override
  Future<List<VideoItem>> search(String query, {int page = 1}) async {
    queries.add(query);
    return [];
  }
}

class _Chinese extends Fake implements LangmeiApi {
  final requests = <(String, int)>[];
  @override
  Future<List<VideoItem>> search(
    SiteDef site,
    String wd, {
    int page = 1,
    int limit = 24,
  }) async {
    requests.add((wd, page));
    if (requests.length == 1) throw StateError('fixture');
    if (page > 1) return [];
    return List.generate(
      24,
      (i) => VideoItem(url: 'https://fixture.test/$i', title: 'Item $i'),
    );
  }
}

class _DramaLayout extends LayoutSettings {
  @override
  List<SiteDef> get enabledLiveSites => const [];

  @override
  List<SiteDef> get enabledVideoSites => [SourceCatalog.huangguo];
}

class _Drama extends Fake implements HuangGuoApi {
  @override
  Future<List<VideoItem>> search(String query, {int page = 1}) async => [
    for (final i in [1, 2])
      VideoItem(
        url: 'https://fixture.test/drama/$i',
        title: '示例 $i',
        badge: '全12集',
        score: '9.2分',
        thumb: 'https://fixture.test/cover.jpg',
      ),
  ];
}

class _Generic extends Fake implements GenericSiteApi {
  final requests = <(String, String, int)>[];
  @override
  Future<List<VideoItem>> search(
    SiteDef site,
    String query, {
    int page = 1,
  }) async {
    requests.add((site.id, query, page));
    return [];
  }
}

mixin _TrackedQueries {
  final queries = <String>[];
  Future<List<VideoItem>> search(String query, {int page = 1}) async {
    queries.add(query);
    return [];
  }
}

class _XQueries extends Fake with _TrackedQueries implements XvideosApi {}

class _DramaQueries extends Fake with _TrackedQueries implements HuangGuoApi {}

void main() {
  testWidgets(
    '85RO uses its exact category term without waiting for translation',
    (t) async {
      final api = _Generic();
      await t.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LayoutSettings>(create: (_) => _KvsLayout()),
            ChangeNotifierProvider(create: (_) => AppSettings()),
            Provider<Translator>.value(value: _Translator()),
            Provider<GenericSiteApi>.value(value: api),
          ],
          child: const MaterialApp(home: SearchScreen(initialQuery: '日本')),
        ),
      );
      await t.pumpAndSettle();
      expect(api.requests, [('ro85', 'japanese', 1)]);
    },
  );

  testWidgets(
    'every enabled built-in and custom provider gets one appropriately localized query',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final layout = LayoutSettings();
      await layout.load();
      await layout.addCustomSite('https://live.example', parser: 'stripchat');
      await layout.addCustomSite('https://china.example', parser: 'md91');
      final translator = _Translator();
      final ph = _English();
      final x = _XQueries();
      final hg = _DramaQueries();
      final api = _Generic();
      await t.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: layout),
            ChangeNotifierProvider(create: (_) => AppSettings()),
            Provider<Translator>.value(value: translator),
            Provider<GenericSiteApi>.value(value: api),
            Provider<XvideosApi>.value(value: x),
            Provider<HuangGuoApi>.value(value: hg),
            Provider<PhubApi>.value(value: ph),
          ],
          child: const MaterialApp(home: SearchScreen(initialQuery: '医生')),
        ),
      );
      await t.pump();
      expect(x.queries, isEmpty);
      expect(hg.queries, ['医生']);
      final sites = [...layout.enabledVideoSites, ...layout.enabledLiveSites];
      expect(
        sites.where((s) => !s.custom).map((s) => s.id),
        unorderedEquals(
          SourceCatalog.all.where((s) => s.ready).map((s) => s.id),
        ),
      );
      expect(api.requests, isNotEmpty);
      expect(api.requests.every((r) => r.$2 == '医生'), isTrue);
      translator.translation.complete('doctor');
      await t.pumpAndSettle();
      expect(x.queries, ['doctor']);
      expect(ph.queries, ['doctor']);
      expect(
        api.requests,
        unorderedEquals([
          for (final site in sites)
            if (!['huangguo', 'pornhub', 'xvideos'].contains(site.id))
              (
                site.id,
                [
                      'md91',
                      'qinav',
                      'papalah',
                      'fangsung',
                    ].contains(site.parserId ?? site.id)
                    ? '医生'
                    : 'doctor',
                1,
              ),
        ]),
      );
      await layout.setSiteHidden(SourceCatalog.stripchat, true);
      await layout.setSiteHidden(SourceCatalog.qinav, true);
      api.requests.clear();
      await t.enterText(find.byType(TextField), '新关键词');
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pumpAndSettle();
      final ids = api.requests.map((r) => r.$1);
      expect(ids, isNot(contains('stripchat')));
      expect(ids, isNot(contains('qinav')));
      expect(ids, contains('chaturbate'));
      expect(ids, containsAll(layout.customSites.map((s) => s.site.id)));
    },
  );

  testWidgets(
    'drama search shares one native cover request and preserves portrait metadata',
    (tester) async {
      const channel = MethodChannel('epickle/browser_http');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requests = <MethodCall>[];
      final result = Completer<Uint8List?>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        requests.add(call);
        return result.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppSettings()),
            ChangeNotifierProvider<LayoutSettings>(
              create: (_) => _DramaLayout(),
            ),
            Provider<Translator>.value(value: _Translator()),
            Provider<HuangGuoApi>.value(value: _Drama()),
          ],
          child: const MaterialApp(home: SearchScreen(initialQuery: '示例')),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests, hasLength(1));
      expect(requests.single.method, 'getBytes');
      expect(requests.single.arguments['aesKeyHex'], isNotNull);
      expect(requests.single.arguments['aesIvHex'], isNotNull);
      expect(
        tester.widget<VideoCard>(find.byType(VideoCard).first).portrait,
        isTrue,
      );
      expect(find.text('全12集'), findsNWidgets(2));
      expect(find.text('9.2分'), findsNWidgets(2));
      result.complete(null);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'native query starts before translation and survives retries and pagination',
    (tester) async {
      final translator = _Translator();
      final english = _English();
      final chinese = _Chinese();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<LayoutSettings>(create: (_) => _Layout()),
            Provider<Translator>.value(value: translator),
            Provider<LangmeiApi>.value(value: chinese),
            Provider<PhubApi>.value(value: english),
          ],
          child: const MaterialApp(home: SearchScreen(initialQuery: '关键词')),
        ),
      );
      await tester.pump();
      expect(chinese.requests, [('关键词', 1)]);
      expect(english.queries, isEmpty);
      translator.translation.complete('keywords');
      await tester.pumpAndSettle();
      expect(english.queries, ['keywords']);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(chinese.requests.last, ('关键词', 1));
      final list = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(VideoResults),
          matching: find.byType(Scrollable),
        ),
      );
      list.position.jumpTo(list.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(chinese.requests.last, ('关键词', 2));
    },
  );

  test(
    'mirror lookup matches an exact host or subdomain on label boundaries',
    () {
      final site = SourceCatalog.xnxx;
      final host = Uri.parse(site.mirrors.first).host;
      expect(SourceCatalog.videoSiteForHost(host), same(site));
      expect(SourceCatalog.videoSiteForHost('media.$host'), same(site));
      expect(SourceCatalog.videoSiteForHost('$host.invalid'), isNull);
    },
  );
}
