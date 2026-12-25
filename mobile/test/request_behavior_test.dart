import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/mitao_api.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/site_tag_feed.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/xvideos_api.dart';

void main() {
  test('generic adapter propagates cancellation without trying more paths',
      () async {
    final adapter = _CancelAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    const site = SiteDef(
      id: 'cancel_fixture',
      name: 'Cancel fixture',
      kind: SiteKind.video,
      tags: [],
      color: 0,
      letter: 'C',
      mirrors: ['https://cancel.fixture.test'],
    );

    await expectLater(
      GenericSiteApi(dio: dio).fetchFeed(site, limit: 1),
      throwsA(isA<DioException>()),
    );
    expect(adapter.requests, 1);
  });

  test('native fallback adapters do not retry after cancellation', () async {
    for (final api in <Future<List<Object>> Function()>[
      () => MitaoApi(dio: Dio()..httpClientAdapter = _CancelAdapter())
          .search('fixture'),
      () => XvideosApi(dio: Dio()..httpClientAdapter = _CancelAdapter())
          .search('fixture'),
    ]) {
      await expectLater(api(), throwsA(isA<DioException>()));
    }
  });

  test('a verification response is not an empty page or pagination end', () async {
    final dio = Dio()
      ..httpClientAdapter = _StatusAdapter(
        200,
        '<html><script>function leastFactor(n) {}</script></html>',
      );
    await expectLater(
      PhubApi(dio: dio).search('fixture', page: 2),
      throwsA(isA<PhubException>().having(
        (e) => e.message,
        'message',
        contains('验证'),
      )),
    );
  });

  test('PH directory uses category pages and excludes seen results', () async {
    final dio = Dio()
      ..httpClientAdapter = _StatusAdapter(200, '''
        <a href="/view_video.php?viewkey=first" title="First video">
          <img src="https://fixture.test/a.jpg"><var class="duration">3:21</var>
        </a>
        <a href="/view_video.php?viewkey=second" title="Second video">
          <img src="https://fixture.test/b.jpg"><var class="duration">4:50</var>
        </a>
      ''');
    final requests = <Uri>[];
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      requests.add(options.uri);
      handler.next(options);
    }));
    final feed = SiteTagFeed(phub: PhubApi(dio: dio));
    final items = await feed.fetch(
      SourceCatalog.pornhub,
      const SiteTag(id: 'cosplay', label: 'Cosplay'),
      page: 2,
      exclude: const {'first'},
    );
    expect(requests.single.queryParameters, {'c': '241', 'page': '2'});
    expect(items.single.viewkey, 'second');
  });

  test('PH search reads current and legacy durations and filters short clips',
      () async {
    final dio = Dio()
      ..httpClientAdapter = _StatusAdapter(200, '''
        <a href="/view_video.php?viewkey=first" title="First video">
          <img src="https://fixture.test/a.jpg"><span class="bgEffect time">3:21</span>
        </a>
        <a href="/view_video.php?viewkey=second" title="Second video">
          <img src="https://fixture.test/b.jpg"><var class="duration">1:05:09</var>
        </a>
        <a href="/view_video.php?viewkey=third" title="Short video">
          <img src="https://fixture.test/c.jpg"><span class="bgEffect time">0:10</span>
        </a>
      ''');
    final items = await PhubApi(dio: dio).search('video');
    expect(items.map((item) => item.viewkey), ['first', 'second']);
    expect(items.map((item) => item.duration), ['3:21', '1:05:09']);
  });

  test('native adapter reports HTTP 429 instead of parsing it as HTML',
      () async {
    final dio = Dio(
      BaseOptions(
        responseType: ResponseType.plain,
        validateStatus: (_) => true,
      ),
    )..httpClientAdapter = _StatusAdapter(429, 'too many requests');

    await expectLater(
      PhubApi(dio: dio).search('fixture'),
      throwsA(
        isA<PhubException>().having(
          (error) => error.toString(),
          'message',
          contains('429'),
        ),
      ),
    );
  });
}

class _CancelAdapter implements HttpClientAdapter {
  int requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests++;
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.cancel,
      error: 'test cancellation',
    );
  }

  @override
  void close({bool force = false}) {}
}

class _StatusAdapter implements HttpClientAdapter {
  _StatusAdapter(this.statusCode, this.body);

  final int statusCode;
  final String body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      ResponseBody.fromString(body, statusCode);

  @override
  void close({bool force = false}) {}
}
