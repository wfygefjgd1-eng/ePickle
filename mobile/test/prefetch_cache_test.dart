import 'dart:async';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/services/feed_detail_cache.dart';
import 'package:epickle/services/feed_list_cache.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/utils/async_pool.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const first = VideoItem(title: '示例', url: 'https://media.example/v1');
  const detail = VideoDetail(
    title: '示例',
    url: 'https://media.example/v1',
    durationSec: 120,
    streams: [],
  );
  tearDown(() {
    FeedListCache.clearAll();
    FeedDetailCache.clearAll();
  });

  test(
    'slow mirror does not hold up another worker, stop leaves queued jobs alone',
    () async {
      final a = Completer<void>(), b = Completer<void>(), c = Completer<void>();
      var current = true;
      final order = <int>[];
      final work = runBounded(
        [0, 1, 2, 3],
        concurrency: 2,
        isCurrent: () => current,
        run: (i) {
          order.add(i);
          return [a, b, c, c][i].future;
        },
      );
      expect(order, [0, 1]);
      b.complete();
      await Future<void>.delayed(Duration.zero);
      expect(order, [0, 1, 2]);
      current = false;
      a.complete();
      c.complete();
      await work;
      expect(order, [0, 1, 2]);
    },
  );

  test(
    'disabled video and hidden live sites never enter the launch queue',
    () async {
      SharedPreferences.setMockInitialValues({});
      final layout = LayoutSettings();
      await layout.load();
      await layout.setEnabledVideoIds(['xvideos']);
      final live = layout.enabledLiveSites.first;
      await layout.setSiteHidden(live, true);
      expect(layout.visibleSites.map((s) => s.id), [
        'xvideos',
        ...SourceCatalog.liveSites
            .where((s) => s.id != live.id)
            .map((s) => s.id),
      ]);
    },
  );

  test(
    'a cleared or consumed pending page never overwrites its successor',
    () async {
      final a = Completer<List<VideoItem>>();
      final before = FeedListCache.stageFirstPage(
        'x',
        () => a.future,
        isCurrent: () => true,
      );
      FeedListCache.clearAll();
      await FeedListCache.stageFirstPage(
        'x',
        () async => [first],
        isCurrent: () => true,
      );
      a.complete([const VideoItem(title: '旧', url: 'old')]);
      await before;
      expect(await FeedListCache.consumeFirstPage('x'), [first]);
      expect(await FeedListCache.consumeFirstPage('x'), isNull);
    },
  );

  test('a failed shared list may fall back to foreground loading', () async {
    final a = Completer<List<VideoItem>>();
    final before = FeedListCache.stageFirstPage(
      'x',
      () => a.future,
      isCurrent: () => true,
    );
    final checked = expectLater(before, throwsStateError);
    final joined = FeedListCache.consumeFirstPage('x');
    a.completeError(StateError('failed'));
    expect(await joined, isNull);
    await checked;
  });

  test('list cache evicts old tabs and keeps the newest snapshot', () {
    for (int i = 0; i < FeedListCache.maxEntries + 1; i++) {
      FeedListCache.put(
        '$i',
        FeedListSnapshot(items: [first], seen: {first.viewkey}, index: 0),
      );
    }
    expect(FeedListCache.take('0'), isNull);
    expect(FeedListCache.take('1')?.items.single, first);
  });

  test('a player can join a detail in flight and owns the only copy', () async {
    final a = Completer<VideoDetail?>();
    final before = FeedDetailCache.stage(
      first.url,
      () => a.future,
      isCurrent: () => true,
    );
    final playback = FeedDetailCache.resolve(
      first.url,
      () => throw StateError('duplicate fetch'),
      isCurrent: () => true,
    );
    a.complete(detail);
    expect(await playback, same(detail));
    expect(await before, isNull);
    expect(FeedDetailCache.take(first.url), isNull);
  });

  test(
    'a delayed empty detail retries only if the user is still on the page',
    () async {
      for (final current in [true, false]) {
        var calls = 0;
        final a = Completer<VideoDetail?>();
        final before = FeedDetailCache.stage(
          first.url,
          () => a.future,
          isCurrent: () => true,
        );
        final play = FeedDetailCache.resolve(first.url, () async {
          calls++;
          return detail;
        }, isCurrent: () => current);
        final checked = expectLater(
          play,
          current ? completion(same(detail)) : throwsStateError,
        );
        a.complete(null);
        await checked;
        await before;
        expect(calls, current ? 1 : 0);
      }
    },
  );
}
