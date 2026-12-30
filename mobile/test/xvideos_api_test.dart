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

XvideosApi fixtureApi(String html) {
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
  return XvideosApi(dio: dio);
}

Future<VideoDetail> detail(String html) =>
    fixtureApi(html).getVideoDetail(page);

String rankedCard(String id, String title, String duration) =>
    """
  <div id="video-thumb-$id" class="thumb-block video" data-video="{}">
    <div class="thumb">
      <a class="thumb-link" href="/video.$id/short-slug" aria-label="Watch">
        <picture><img src="https://fixture.test/blank.gif"
          data-src="https://fixture.test/$id.jpg" alt="$title"></picture>
      </a>
    </div>
    <div class="thumb-under">
      <div class="title" title="$title">
        <a href="/video.$id/short-slug" target="_blank">$title</a>
      </div>
      <span class="duration-container">$duration</span>
    </div>
  </div>""";

void main() {
  test(
    'ranking page keeps separate cover and title links in one card',
    () async {
      final api = fixtureApi(
        [
          rankedCard(
            'aa',
            'Coast &amp; city',
            '<span class="duration">17 min</span>',
          ),
          rankedCard(
            'bb',
            'Coast trail',
            '<span class="duration">43 sec</span>',
          ),
        ].join(),
      );
      final result = await api.fetchFeed(limit: 40, maxUrls: 1);
      final cards = {for (final item in result) item.viewkey: item};
      expect(cards, hasLength(2));
      expect(cards['aa']!.duration, '17 min');
      expect(cards['aa']!.title, 'Coast & city');
      expect(cards['aa']!.thumb, 'https://fixture.test/aa.jpg');
      expect(cards['bb']!.duration, '43 sec');
      expect(cards['bb']!.title, 'Coast trail');
      expect(cards['bb']!.thumb, 'https://fixture.test/bb.jpg');
    },
  );

  test(
    'mixed ranking and classic cards isolate missing and duplicate data',
    () async {
      final api = fixtureApi(
        [
          rankedCard('aa', 'Coast trail', ''),
          """
        <div id="video_bb" class="frame-block thumb-block">
          <a href="/video.bb/another"><img data-src="https://fixture.test/bb.jpg"></a>
          <p class="title"><a href="/video.bb/another" title="Coast classic">Coast classic
            <span class="duration">8 min</span></a></p>
        </div>""",
          rankedCard(
            'cc',
            'A different topic',
            '<span class="duration">3 min</span>',
          ),
          rankedCard(
            'bb',
            'Coast duplicate',
            '<span class="duration">45 min</span>',
          ),
        ].join(),
      );
      final matches = await api.search('coast');
      expect(matches.map((item) => item.viewkey), ['aa', 'bb']);
      expect(matches.map((item) => item.duration), ['-', '8 min']);
      expect(matches.last.thumb, 'https://fixture.test/bb.jpg');
      final unseen = await api.fetchFeed(maxUrls: 1, exclude: {'aa', 'cc'});
      expect(unseen.single.title, 'Coast classic');
    },
  );

  test('entity decoding keeps literal text and hyphenated page titles', () async {
    final cards = await fixtureApi(
      rankedCard(
        'dd',
        'Coast &#x2014; &quot;Part-2&quot; &amp;amp; &#39;Dawn&#39;',
        '<span class="duration">8 min</span>',
      ),
    ).fetchFeed(maxUrls: 1);
    expect(cards.single.title, "Coast — \"Part-2\" &amp; 'Dawn'");
    final fallback = await detail(
      '<title>Part-2 - Coast &#8211; Bay - XVIDEOS.COM</title>${currentPage({})}',
    );
    expect(fallback.title, 'Part-2 - Coast – Bay');
    final structured = await detail(
      currentPage({'name': 'Map <A> &amp; Trail &#x1f30a;'}),
    );
    expect(structured.title, 'Map <A> & Trail 🌊');
  });

  test('legacy titles retain escaped quotes', () async {
    const stream =
        "html5player.setVideoHLS('https://fixture.test/master.m3u8');";
    final single = await detail(
      r"html5player.setVideoTitle('It\'s a walk');"
      '$stream',
    );
    final double = await detail(
      r'html5player.setVideoTitle("Day \"two\"");'
      '$stream',
    );
    expect(single.title, "It's a walk");
    expect(double.title, 'Day "two"');
  });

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
