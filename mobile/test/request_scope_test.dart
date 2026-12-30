import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/utils/request_scope.dart';
import 'package:flutter_test/flutter_test.dart';

class _SlowResponses implements HttpClientAdapter {
  final tokens = <CancelToken>[];
  final bothStarted = Completer<void>();
  final body = Completer<String>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    tokens.add(options.cancelToken!);
    if (tokens.length == 2) bothStarted.complete();
    final data = await Future.any([
      body.future,
      if (cancelFuture != null)
        cancelFuture.then<String>(
          (_) => throw DioException(
            requestOptions: options,
            type: DioExceptionType.cancel,
          ),
        ),
    ]);
    return ResponseBody.fromString(data, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  for (final generic in [false, true]) {
    test(
      'closing playback preserves a sibling search (generic=$generic)',
      () async {
        final server = _SlowResponses();
        final dio = Dio()..httpClientAdapter = server;
        final search = RequestScope();
        final player = RequestScope();
        final Future<Object> Function() searchCall;
        final Future<Object> Function() detailCall;
        if (generic) {
          const site = SiteDef(
            id: 'ro85',
            name: 'fixture',
            tags: [],
            color: 0,
            letter: 'A',
            kind: SiteKind.video,
            mirrors: ['https://example.invalid'],
          );
          final api = GenericSiteApi(dio: dio);
          searchCall = () => api.search(site, 'sunrise');
          detailCall = () =>
              api.getVideoDetail(site, 'https://example.invalid/v/1.html');
        } else {
          final api = PhubApi(dio: dio);
          searchCall = () => api.search('sunrise');
          detailCall = () => api.getVideoDetail(
            'https://www.pornhub.com/view_video.php?viewkey=test',
          );
        }
        final results = search.run(searchCall);
        final detail = player.run(detailCall);
        await server.bothStarted.future.timeout(const Duration(seconds: 3));
        final cancelled = expectLater(
          detail,
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );
        player.cancel('back');
        await cancelled;
        expect(server.tokens.where((t) => t.isCancelled), hasLength(1));
        server.body.complete(
          generic
              ? '''
        <div id="list_videos_videos_list_search_result_items">
           <div class="item"><a href="/v/12345.html" title="Sunrise">
              <img data-original="/img.jpg"><div class="duration">13:47</div>
           </a></div>
        </div>
      '''
              : '''
        <a href="/view_video.php?viewkey=first" title="Sunrise">
          <img src="https://fixture.test/a.jpg"><var class="duration">3:21</var>
        </a>''',
        );
        expect(await results, hasLength(1));
        search.cancel();
        expect(
          server.tokens.where((t) => t.isCancelled),
          hasLength(1),
          reason: 'completed calls must detach',
        );
        expect(server.tokens, hasLength(2));
      },
    );
  }

  test(
    'a completed provider call detaches and a later stage observes cancellation',
    () async {
      final provider = RequestScope();
      final route = RequestScope();
      final gate = Completer<void>();
      final first = route.run(provider.acquire);
      route.run(() => provider.release(first));
      final next = route.run(() async {
        await gate.future;
        return provider.acquire();
      });
      route.cancel();
      gate.complete();
      expect((await next).isCancelled, isTrue);
      expect(first.isCancelled, isFalse);
      final sibling = provider.acquire();
      expect(sibling.isCancelled, isFalse);
      provider.cancel();
      expect(sibling.isCancelled, isTrue);
      expect(first.isCancelled, isFalse);
    },
  );

  test('an external cancel token retires only pending calls', () async {
    final parent = CancelToken();
    final provider = RequestScope(parent: parent);
    final complete = provider.acquire();
    provider.release(complete);
    final active = provider.acquire();
    parent.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(active.isCancelled, isTrue);
    expect(complete.isCancelled, isFalse);
    expect(provider.acquire().isCancelled, isTrue);
  });
}
