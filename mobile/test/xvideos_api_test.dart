import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/services/scrape_exception.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:flutter_test/flutter_test.dart';

const page = 'https://www.xvideos.com/video.abc/fixture';
const player = '<script>html5player.setupVideo();</script>';
const media = 'https://edge.xvideos-cdn.com/a/video_360p.mp4?sig=abc%2B&n=1';
const poster = 'https://img.fixture.test/cover.jpg';

String metadata(Map<String, dynamic> fields) =>
    '<script type="application/ld+json">${jsonEncode(fields)}</script>';

String currentPage(Map<String, dynamic> fields) =>
    player + metadata({'@type': 'VideoObject', 'contentUrl': media, ...fields});

Future<VideoDetail> detail(String html) {
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) => handler.resolve(
          Response<String>(
            requestOptions: request,
            statusCode: 200,
            data: html,
          ),
        ),
      ),
    );
  return XvideosApi(dio: dio).getVideoDetail(page);
}

void main() {
  test(
    'current player reads the published video, duration and poster list',
    () async {
      final result = await detail('''
      $player
      <script type="application/ld+json">invalid json</script>
      ${metadata({'@type': 'Organization', 'contentUrl': media})}
      <script>const related = {"contentUrl":"https://edge.xvideos-cdn.com/preview.mp4"}</script>
      <script id="film" type='application/ld+json'>
      {
        "@type": "VideoObject", "name": "Coast & City", "duration": "PT01H02M03S",
        "thumbnailUrl": [null, "$poster"],
        "contentUrl": "https:\\/\\/edge.xvideos-cdn.com\\/a\\/video_360p.mp4?sig=abc%2B&amp;n=1"
      }
      </script>
    ''');
      expect(result.url, page);
      expect(result.title, 'Coast & City');
      expect(result.streams.single.url, media);
      expect(result.preferredStream?.height, 360);
      expect(result.durationSec, 3723);
      expect(result.thumb, poster);
      expect(result.prefersBrowserPlayer, isFalse);
    },
  );

  test(
    'unlabelled MP4 keeps automatic quality and uses the page title',
    () async {
      final html = currentPage({
        'contentUrl': 'https://xvideos-cdn.com/film.mp4',
        'thumbnailUrl': poster,
        'duration': 'PT9M4.5S',
      });
      final result = await detail('<title>Example</title>$html');
      expect(result.title, 'Example');
      expect(result.streams.single.label, 'auto');
      expect(result.durationSec, 544);
      expect(result.thumb, poster);
    },
  );

  test(
    'legacy player keeps its quality choices before structured fallback',
    () async {
      final result = await detail('''
      $player
      ${metadata({'@type': 'VideoObject', 'contentUrl': media})}
      <script>
        html5player.setVideoTitle('Seaside');
        html5player.setVideoHLS('https://fixture.test/master.m3u8');
        html5player.setVideoUrlHigh("https://fixture.test/high.mp4");
        html5player.setVideoUrlLow('https://fixture.test/low.mp4');
      </script>
    ''');
      expect(result.title, 'Seaside');
      expect(result.streams.map((s) => s.height), [720, 360, 240]);
      expect(result.preferredStream?.url, 'https://fixture.test/master.m3u8');
    },
  );

  test(
    'never selects previews, unrelated URLs or a page without the player',
    () async {
      for (final bad in [
        'https://edge.xvideos-cdn.com/preview.mp4',
        'https://edge.xvideos-cdn.com/TRAILER.mp4',
        'https://xvideos-cdn.com.example.test/clip.mp4',
        'https://example.test@edge.xvideos-cdn.com/clip.mp4',
        'http://edge.xvideos-cdn.com/clip.mp4',
        'https://edge.xvideos-cdn.com/clip.mp4.html',
        page,
      ]) {
        await expectLater(
          detail(currentPage({'contentUrl': bad})),
          throwsA(isA<ScrapeException>()),
          reason: bad,
        );
      }
      for (final html in [
        metadata({'@type': 'VideoObject', 'contentUrl': media}),
        currentPage({'@type': 'ItemList'}),
        currentPage({'requiresSubscription': true}),
        currentPage({'isAccessibleForFree': false}),
        currentPage({
          'contentUrl': [media],
        }),
      ]) {
        await expectLater(detail(html), throwsA(isA<ScrapeException>()));
      }
    },
  );
}
