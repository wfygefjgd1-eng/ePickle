import 'dart:async';

import 'package:epickle/models/video_item.dart';
import 'package:epickle/screens/search_screen.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/huangguo_api.dart';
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
  List<SiteDef> get enabledVideoSites => [
    SiteDef.customFromUrl('https://fixture.test', parserId: 'langmei'),
    SourceCatalog.pornhub,
  ];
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

void main() {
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
