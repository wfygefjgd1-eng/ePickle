import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:epickle/models/video_item.dart';
import 'package:epickle/services/watch_history.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('playback and saved titles keep Chinese and episode numbers', () {
    const item = VideoItem(url: 'https://fixture.test/a', title: '秋日');
    expect(SavedVideo.playbackTitle(item, 'Autumn'), '秋日');
    expect(SavedVideo.playbackTitle(item, '  HTTPS://fixture.test/a'), '秋日');
    expect(SavedVideo.playbackTitle(item, '//fixture.test/a'), '秋日');
    expect(SavedVideo.playbackTitle(item, ' 秋日 · 正片 '), '秋日 · 正片');
    final episode = item.copyWith(episode: 2, title: '秋日 第 2 集');
    expect(SavedVideo.playbackTitle(episode, '秋日'), '秋日 第 2 集');
    expect(SavedVideo.playbackTitle(episode.copyWith(title: ''), '秋日'), '秋日');
    expect(SavedVideo.playbackTitle(item.copyWith(title: item.url), null), '');
    expect(SavedVideo.playbackTitle(item.copyWith(title: 'Autumn'), '秋日'), '秋日');
  });

  test(
    'first-use reads once and persists concurrent changes in order',
    () async {
      final dir = await Directory.systemTemp.createTemp('epickle-history-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/watch_history_v1.json');
      await file.writeAsString('[{"url":"old","title":"Original"}]');
      final directory = Completer<Directory>();
      var lookups = 0;
      final history = WatchHistory(
        supportDirectory: () {
          lookups++;
          return directory.future;
        },
      );
      const first = VideoItem(url: 'series', episode: 1, title: 'One');
      const second = VideoItem(url: 'series', episode: 2, title: 'Two');
      final writes = [history.record(first), history.record(second)];
      expect(lookups, 1);
      directory.complete(dir);
      await Future.wait(writes);
      List<dynamic> entries() => jsonDecode(file.readAsStringSync()) as List;
      expect(entries().map((e) => e['title']), ['Two', 'One', 'Original']);

      await Future.wait([
        history.record(first),
        history.clear(),
        history.record(second),
      ]);
      expect(entries().map((e) => e['title']), ['Two']);
      await Future.wait([history.clear(), history.clear()]);
      expect(entries(), isEmpty);
      expect(lookups, 1);
      expect(await dir.list().length, 1);
    },
  );

  group('playback records and likes', () {
    late Directory dir;
    late WatchHistory history;
    late DateTime now;

    WatchHistory open() =>
        WatchHistory(supportDirectory: () async => dir, now: () => now);
    const video = VideoItem(
      url: 'https://demo.example/video/12',
      title: '海岸线',
      thumb: 'https://image.invalid/preview.jpg',
      duration: '01:23',
      directUrl: 'https://stream.invalid/secret.m3u8?token=123',
    );

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('gan-private-');
      now = DateTime(2026, 12, 17, 8, 15);
      history = open();
    });
    tearDown(() async => dir.delete(recursive: true));

    test(
      'exit time, likes and page references survive relaunch without media metadata',
      () async {
        await history.load();
        final session = WatchSession(history);
        session.started(video, siteId: 'test', title: '海岸线 · 正片');
        expect(history.items.single.time, now);
        now = now.add(const Duration(seconds: 42));
        final liked = now;
        final writing = history.toggleLike(video, siteId: 'test');
        now = now.add(const Duration(minutes: 4));
        session.leaving();
        await writing;
        final next = open();
        await next.load();
        expect(next.items.single.time!.toLocal(), now);
        expect(next.items.single.title, '海岸线 · 正片');
        expect(next.likes.single.time!.toLocal(), liked);
        expect(next.likes.single.siteId, 'test');
        expect(next.likes.single.item.url, video.url);
        expect(next.likes.single.item.directUrl, isNull);
        expect(next.isLiked(video, siteId: 'test'), isTrue);
        final files = dir.listSync().whereType<File>().toList();
        expect(files.length, 2);
        for (final file in files) {
          expect(file.path.endsWith('.pending'), isFalse);
          final content = await file.readAsString();
          for (final term in [
            'duration',
            'token=',
            'directUrl',
            'thumb',
            'stream.invalid',
          ]) {
            expect(content, isNot(contains(term)));
          }
        }
        await next.toggleLike(video, siteId: 'test');
        final reopened = open();
        await reopened.load();
        expect(reopened.likes, isEmpty);
        expect(reopened.items, hasLength(1));
      },
    );

    test(
      'the last active route owns the timestamp, even during a cold load',
      () async {
        final first = WatchSession(history);
        final second = WatchSession(history);
        first.started(video);
        now = now.add(const Duration(minutes: 2));
        final last = now;
        second.started(
          video.copyWith(url: 'https://demo.example/next', title: '下一条'),
        );
        await history.load();
        now = now.add(const Duration(minutes: 3));
        first.leaving();
        expect(history.items.first.title, '下一条');
        expect(history.items.first.time, last);
        second.leaving();
        expect(history.items.first.time, now);
        await history.toggleLike(video);
        final next = open();
        await next.load();
        expect(next.items.first.time!.toLocal(), now);
        expect(next.items, hasLength(2));
      },
    );

    test(
      'revisits are newest first, mirrors agree, providers and episodes remain distinct',
      () async {
        const id = 'demo';
        final other = video.copyWith(url: 'https://mirror.example/video/12');
        final one = video.copyWith(episode: 1, episodeTotal: 8);
        final two = video.copyWith(episode: 2, episodeTotal: 8);
        await history.record(video, siteId: id);
        await history.record(two, siteId: id);
        await history.record(other, siteId: id);
        expect(history.items.map((v) => v.item.url), [other.url, two.url]);
        await history.toggleLike(video, siteId: id);
        expect(history.isLiked(other, siteId: id), isTrue);
        expect(history.isLiked(other, siteId: 'different'), isFalse);
        expect(history.isLiked(one, siteId: id), isFalse);
        await history.toggleLike(one, siteId: id);
        expect(history.isLiked(two, siteId: id), isFalse);
        await history.toggleLike(two, siteId: id);
        final next = open();
        await next.load();
        expect(next.likes.map((v) => v.item.episode), [2, 1, null]);
        expect(next.likes.first.item.episodeTotal, 8);
      },
    );

    test(
      'history limits never discard a like and concurrent toggles keep their final state',
      () async {
        final all = List.generate(
          WatchHistory.maxItems + 7,
          (i) => video.copyWith(url: 'https://demo.example/v/$i'),
        );
        await Future.wait([
          for (final item in all) history.record(item),
          for (final item in all) history.toggleLike(item),
          history.toggleLike(all.first),
          history.toggleLike(all.first),
        ]);
        final next = open();
        await next.load();
        expect(next.items, hasLength(WatchHistory.maxItems));
        expect(next.items.first.item.url, all.last.url);
        expect(next.likes, hasLength(all.length));
        expect(next.likes.first.item.url, all.first.url);
        await next.clear();
        final cleared = open();
        await cleared.load();
        expect(cleared.items, isEmpty);
        expect(cleared.likes, isEmpty);
      },
    );

    test(
      'missing legacy dates and malformed rows do not lose good titles or invent times',
      () async {
        await File('${dir.path}/watch_history_v1.json').writeAsString(
          jsonEncode([
            null,
            'bad',
            {'url': 1},
            {'title': 'missing'},
            {
              'url': 'https://www.xvideos.com/video.123/a',
              'title': '之前观看',
              'time': 'invalid',
            },
            {'url': 'https://stripchat.com/demo', 'title': '示例直播'},
          ]),
        );
        await File(
          '${dir.path}/liked_videos_v1.json',
        ).writeAsString('not JSON');
        await history.load();
        expect(history.items.map((v) => v.siteId), ['xvideos']);
        expect(history.items.first.time, isNull);
        expect(
          await File('${dir.path}/watch_history_v1.json').readAsString(),
          isNot(contains('stripchat')),
        );
        expect(history.likes, isEmpty);
        await history.record(
          const VideoItem(
            url: 'https://www.xvideos.com/video.123/b',
            title: '重新观看',
          ),
          siteId: 'xvideos',
        );
        expect(history.items, hasLength(1));
        expect(history.items.first.title, '重新观看');
        expect(history.items.first.time, now);
      },
    );

    test(
      'live rooms have stable likes but never leave history, even for custom mirrors',
      () async {
        const room = VideoItem(
          url: 'https://one.test/RadioRoom/',
          title: 'RadioRoom',
        );
        const site = 'custom_chaturbate_1';
        final other = room.copyWith(url: 'https://two.test/radioroom?ref=home');
        final session = WatchSession(history);
        await history.record(video, siteId: 'xnxx');
        final stamp = now;
        now = now.add(const Duration(hours: 1));
        session.started(room, siteId: site);
        session.leaving();
        await history.record(other, siteId: 'chaturbate');
        await history.record(room.copyWith(duration: 'LIVE'));
        await history.toggleLike(room, siteId: site);
        expect(history.isLiked(other, siteId: site), isTrue);
        expect(history.isLiked(other, siteId: 'stripchat'), isFalse);
        final restored = open();
        await restored.load();
        expect(restored.items.single.time!.toLocal(), stamp);
        expect(restored.likes.single.isLive, isTrue);
        expect(restored.likes.single.item.duration, 'LIVE');
        await restored.toggleLike(other, siteId: site);
        expect(restored.likes, isEmpty);
      },
    );

    test(
      'a delayed translation never changes order, resurrects a like or replaces a newer title',
      () async {
        final original = video.copyWith(title: 'Coast');
        await history.record(original);
        await history.toggleLike(original);
        final key = history.items.first.key;
        final watched = now;
        now = now.add(const Duration(hours: 2));
        await history.record(video.copyWith(url: 'https://demo.example/other'));
        await history.translateTitle(key, 'Coast', '海岸');
        expect(history.items.last.time, watched);
        expect(history.items.last.title, '海岸');
        expect(history.likes.single.time, watched);
        final next = open();
        await next.load();
        expect(next.likes.single.title, '海岸');
        await next.record(original);
        expect(next.items.first.title, '海岸');
        await next.toggleLike(original);
        await next.translateTitle(key, 'Coast', '迟到的翻译');
        expect(next.likes, isEmpty);
        expect(next.items.first.title, '海岸');
        final session = WatchSession(next);
        session.started(video, title: 'English detail');
        expect(next.items.first.title, video.title);
        await next.clear();
        await next.translateTitle(key, 'Coast', '海岸');
        expect(next.items, isEmpty);
      },
    );

    test(
      'failed history write does not block likes and retries on the next change',
      () async {
        await history.load();
        final blocked = await Directory(
          '${dir.path}/watch_history_v1.json.pending',
        ).create();
        await Future.wait([history.record(video), history.toggleLike(video)]);
        final first = open();
        await first.load();
        expect(first.likes.single.title, video.title);
        expect(first.items, isEmpty);
        await blocked.delete();
        await history.toggleLike(video);
        final second = open();
        await second.load();
        expect(second.items.single.title, video.title);
        expect(second.likes, isEmpty);
      },
    );

    test(
      'resuming a retained player only updates the last started episode',
      () async {
        final session = WatchSession(history);
        final item = video.copyWith(episode: 3, title: '海岸线 第3集');
        await history.load();
        session.resumed(item);
        expect(history.items, isEmpty);
        session.started(item, title: '海岸线');
        expect(history.items.first.title, item.title);
        session.leaving();
        now = now.add(const Duration(minutes: 10));
        session.resumed(video);
        expect(history.items.single.time, isNot(now));
        session.resumed(item);
        expect(history.items.single.time, now);
        now = now.add(const Duration(minutes: 1));
        session.leaving();
        await history.toggleLike(item);
        final next = open();
        await next.load();
        expect(next.items.single.time!.toLocal(), now);
        expect(next.items.single.item.episode, 3);
      },
    );

    test(
      'reset removes pending snapshots and reports incomplete cleanup',
      () async {
        for (final name in ['watch_history_v1.json', 'liked_videos_v1.json']) {
          await File('${dir.path}/$name').writeAsString('[]');
          await File('${dir.path}/$name.pending').writeAsString('[]');
        }
        await WatchHistory.removeSavedFiles(dir);
        expect(dir.listSync(), isEmpty);
        await WatchHistory.removeSavedFiles(dir);
        final blocked = await Directory(
          '${dir.path}/watch_history_v1.json',
        ).create();
        final other = await File('${dir.path}/liked_videos_v1.json').create();
        await expectLater(
          WatchHistory.removeSavedFiles(dir),
          throwsA(isA<FileSystemException>()),
        );
        expect(await other.exists(), isFalse);
        await blocked.delete();
      },
    );

    test('snapshots only change when their list changes', () async {
      final empty = history.likes;
      await history.load();
      const raw = VideoItem(title: 'Sunrise', url: 'https://example.org/one');
      await history.toggleLike(raw, siteId: 's');
      final liked = history.likes;
      expect(identical(liked, history.likes), isTrue);
      expect(empty, isEmpty);
      expect(() => liked.clear(), throwsUnsupportedError);
      await history.record(raw, siteId: 's');
      expect(history.likes, same(liked));
      final viewed = history.items;
      expect(viewed, same(history.items));
      await history.translateTitle(liked.single.key, 'Sunrise', '日出');
      expect(viewed.single.title, 'Sunrise');
      expect(liked.single.title, 'Sunrise');
      expect(history.likes.single.title, '日出');
      expect(history.items.single.title, '日出');
      final translated = history.items;
      await history.toggleLike(raw, siteId: 's');
      expect(history.items, same(translated));
      expect(history.likes, isEmpty);
      await history.clear();
      expect(history.items, isEmpty);
    });

    test(
      'large libraries survive background JSON and concurrent changes',
      () async {
        final file = File('${dir.path}/liked_videos_v1.json');
        await file.writeAsString(
          jsonEncode([
            for (var i = 0; i < 600; i++)
              {
                'url': 'https://example.org/video/$i',
                'siteId': 's',
                'title': 'title $i',
              },
            {'url': ''},
            {
              'url': 'https://example.org/video/0',
              'siteId': 's',
              'title': 'duplicate',
            },
          ]),
        );
        final empty = history.likes;
        await history.load();
        expect(empty, isEmpty);
        expect(history.likeCount, 600);
        expect(history.likes.first.title, 'title 0');
        final first = history.likes.first;
        await Future.wait([
          history.toggleLike(video),
          history.translateTitle(first.key, first.title, '首项'),
          history.toggleLike(history.likes.last.item, siteId: 's'),
        ]);
        final next = open();
        await next.load();
        expect(next.likeCount, 600);
        expect(next.likes.first.title, video.title);
        expect(next.likes[1].title, '首项');
        expect(next.likes.last.title, 'title 598');
        final changing = next.toggleLike(video);
        await Future.wait([changing, next.wipeForExit()]);
        expect(next.likes, isEmpty);
        expect(dir.listSync(), isEmpty);
      },
    );

    test(
      'a confirmed reset drains pending writes and ignores late playback and exit callbacks',
      () async {
        await history.load();
        final session = WatchSession(history);
        session.started(video);
        final writing = history.toggleLike(video);
        final clearing = history.wipeForExit();
        session.leaving();
        await Future.wait([
          writing,
          clearing,
          history.record(video),
          history.toggleLike(video),
        ]);
        expect(history.wiping, isTrue);
        expect(history.items, isEmpty);
        expect(history.likes, isEmpty);
        expect(dir.listSync(), isEmpty);
        final next = open();
        await next.load();
        expect(next.items, isEmpty);
        expect(next.likes, isEmpty);
      },
    );
  });
}
