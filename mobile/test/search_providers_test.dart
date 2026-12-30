import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/services/mirror_ranker.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Requests {
  _Requests(this.reply) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          sent.add(request);
          final response = reply(request);
          handler.resolve(
            Response<String>(
              requestOptions: request,
              data: response.body,
              statusCode: response.code,
              headers: Headers.fromMap({
                if (response.location != null) 'location': [response.location!],
              }),
            ),
          );
        },
      ),
    );
  }

  final Dio dio = Dio();
  final sent = <RequestOptions>[];
  final _Page Function(RequestOptions request) reply;
  GenericSiteApi get api => GenericSiteApi(dio: dio);
}

class _Page {
  const _Page(this.body, {this.code = 200, this.location});
  final String body;
  final int code;
  final String? location;
}

SiteDef _site(String parser) =>
    SiteDef.customFromUrl('https://fixture.test', parserId: parser);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    MirrorRanker.instance.reset();
  });
  tearDown(MirrorRanker.instance.reset);

  test(
    'TNAFlix keeps the eager first cover and lazy covers on their own rows',
    () async {
      final requests = _Requests(
        (_) => const _Page('''
      <div class="row video-list">
        <div class="col-xs-6">
          <a href="/a/trip/video123"><img src="/one.jpg" alt="First"></a>
          <div class="thumb-icon max-quality">HD</div>
          <div class="thumb-icon video-duration">01:03:45</div>
          <a href="/a/trip/video123" class="video-title">First story</a>
        </div>
        <div class="col-xs-6">
          <a href="/b/trip/video124" title=""><img src="/placeholder.gif" data-src="/two.jpg"></a>
          <div class="thumb-icon video-duration">02:17</div>
          <a href="/b/trip/video124" class="video-title">Second story</a>
        </div>
      </div>'''),
      );
      final items = await requests.api.fetchFeed(
        _site('tnaflix'),
        tagId: 'hot',
      );
      expect(items.map((e) => e.title), ['First story', 'Second story']);
      expect(items.map((e) => e.thumb), [
        'https://fixture.test/one.jpg',
        'https://fixture.test/two.jpg',
      ]);
      expect(items.map((e) => e.duration), ['1:03:45', '2:17']);
      expect(requests.sent, hasLength(1));
    },
  );

  test(
    'a missing QiAV label reads the HLS duration once, never a related card',
    () async {
      final requests = _Requests(
        (request) => _Page(switch (request.uri.path) {
          '/video/1.html' =>
            '<meta property="video:duration" content=""><iframe src="/embed/1.html"></iframe><span class="note">59:59</span>',
          '/embed/1.html' =>
            '<video><source src="https://fixture.test/main.m3u8"></video>',
          '/main.m3u8' =>
            '#EXTM3U\n#EXTINF:64,\npart.ts\n#EXTINF:6,\ntail.ts\n#EXT-X-ENDLIST',
          _ => throw StateError('unexpected route'),
        }),
      );
      final api = requests.api;
      final site = _site('qinav');
      const item = VideoItem(
        url: 'https://fixture.test/video/1.html',
        title: '海边',
      );
      expect(
        await api.resolveFeedDuration(site, item.copyWith(duration: '2:13')),
        isNull,
      );
      expect(requests.sent, isEmpty);
      final first = api.resolveFeedDuration(site, item);
      expect(api.resolveFeedDuration(site, item), same(first));
      expect(await first, '1:10');
      expect(await api.resolveFeedDuration(site, item), '1:10');
      expect(requests.sent, hasLength(3));
    },
  );

  test(
    'a single-quoted HLS URL cannot generate a second script fragment',
    () async {
      final requests = _Requests(
        (_) => const _Page(
          "<script>const url = 'https://fixture.test/a.m3u8?ts=42&v=2';</script>",
        ),
      );
      final detail = await requests.api.getVideoDetail(
        _site('qinav'),
        'https://fixture.test/video/1.html',
      );
      expect(
        detail.streams.single.url,
        'https://fixture.test/a.m3u8?ts=42&v=2',
      );
    },
  );

  for (final code in [404, 410, 503]) {
    test(
      'missing duration distinguishes a gone playlist from HTTP $code',
      () async {
        final requests = _Requests(
          (request) => request.uri.path == '/video/1.html'
              ? const _Page(
                  "<script>const u = 'https://fixture.test/file.m3u8';</script>",
                )
              : _Page('unavailable', code: code),
        );
        final api = requests.api;
        final value = await api.resolveFeedDuration(
          _site('qinav'),
          const VideoItem(
            url: 'https://fixture.test/video/1.html',
            title: 'Clouds',
          ),
        );
        expect(value, code == 503 ? null : '暂不可用');
      },
    );
  }

  test(
    '85RO reads the active directory, never the shared header shelf',
    () async {
      final requests = _Requests(
        (_) => const _Page('''
      <div class="item"><a href="/v/77777.html" title="推荐">
        <img src="/other.jpg"><span class="duration">9:00</span></a></div>
      <div id="list_videos_common_videos_list_items">
        <div class="item"><a href="/v/12345.html" title="本页内容">
          <img data-original="/right.jpg"><span class="duration">7:08</span></a></div>
      </div>'''),
      );
      final rows = await requests.api.fetchFeed(
        _site('ro85'),
        tagId: 'city',
        page: 2,
      );
      expect(rows.single.title, '本页内容');
      expect(rows.single.thumb, 'https://fixture.test/right.jpg');
      expect(rows.single.duration, '7:08');
      expect(requests.sent.single.uri.path, '/tags/city/2/');
    },
  );

  test(
    'xHamster hot follows the numbered path and reads the full video list',
    () async {
      Map<String, Object> card(int i) => {
        'pageURL': '/videos/trip-$i',
        'title': 'Lake $i',
        'duration': 62,
        'thumbURL': '/$i.jpg',
      };
      final data = jsonEncode({
        'momentsList': {
          'videoThumbProps': [card(80)],
        },
        'layoutPage': {
          'videoListProps': {
            'videoThumbProps': [for (int i = 0; i < 50; i++) card(i), card(49)],
          },
        },
        'searchResult': {
          'videoThumbProps': [card(90)],
        },
      });
      final requests = _Requests(
        (_) => _Page('<script>window.initials=$data;</script>'),
      );
      final rows = await requests.api.fetchFeed(
        _site('xhamster'),
        page: 2,
        limit: 60,
      );
      expect(requests.sent.single.uri.path, '/2');
      expect(rows, hasLength(50));
      expect(rows.last.title, 'Lake 49');
      expect(rows.last.duration, '1:02');
      expect(rows.last.thumb, 'https://fixture.test/49.jpg');
    },
  );

  test('category state and search state cannot be confused', () async {
    final data = jsonEncode({
      'trendingVideoListProps': {
        'videoThumbProps': [
          {
            'pageURL': '/videos/night',
            'title': 'Night',
            'duration': 98,
            'thumbURL': '/night.jpg',
          },
        ],
      },
      'searchResult': {
        'videoThumbProps': [
          {
            'pageURL': '/videos/beach',
            'title': 'Beach',
            'duration': 99,
            'thumbURL': '/beach.jpg',
          },
        ],
      },
    });
    final requests = _Requests(
      (_) => _Page('<script>window.initials=$data;</script>'),
    );
    final api = requests.api;
    expect(
      (await api.fetchFeed(_site('xhamster'), tagId: 'beach')).single.title,
      'Night',
    );
    expect(
      (await api.search(_site('xhamster'), 'beach')).single.title,
      'Beach',
    );
    expect(requests.sent, hasLength(2));
  });

  test(
    'a restricted home page cannot satisfy PH feeds, categories or search',
    () async {
      final requests = _Requests(
        (_) => const _Page(
          '''
      <body class="sfw-page logged-out"><div id="singleFeedSection">
      <a href="/view_video.php?viewkey=ignored" title="Beach">
      <img src="/beach.jpg"><var class="duration">3:21</var></a></div></body>''',
        ),
      );
      final ph = PhubApi(dio: requests.dio);
      final blocked = throwsA(
        isA<ScrapeException>().having(
          (e) => e.message,
          'message',
          contains('受限首页'),
        ),
      );
      await expectLater(ph.fetchCategory(1, page: 1, exclude: {}), blocked);
      await expectLater(ph.search('beach'), blocked);
      await expectLater(ph.fetchRecommend(maxUrls: 1), blocked);
      expect(requests.sent, hasLength(3));
    },
  );

  test(
    'QinAV posts the original form and follows only the selected numeric tag and page',
    () async {
      final requests = _Requests((request) {
        if (request.method == 'POST') {
          return const _Page('', code: 302, location: '/tags/123.html');
        }
        return const _Page('''
        <a href="/video/501.html"><li class="image">
          <img img="https://fixture.test/a.jpg"><span class="note">03:41</span>
        </li><li class="title">星空和城市</li></a>
      ''');
      });
      final videos = await requests.api.search(
        _site('qinav'),
        '星空 & 城市',
        page: 2,
      );
      expect(requests.sent.map((e) => e.method), ['POST', 'GET']);
      expect(requests.sent.first.uri.queryParameters, {
        'module': 'tags',
        'action': 'keyword',
      });
      expect(requests.sent.first.data, {'keyword': '星空 & 城市'});
      expect(
        requests.sent.first.contentType,
        Headers.formUrlEncodedContentType,
      );
      expect(requests.sent.last.uri.path, '/tags/123-2.html');
      expect(videos.single.title, '星空和城市');
      expect(videos.single.duration, '03:41');
      expect(videos.single.thumb, 'https://fixture.test/a.jpg');
    },
  );

  test('an unexpected form redirect is never followed', () async {
    final requests = _Requests(
      (_) => const _Page(
        '',
        code: 302,
        location: 'https://unrelated.test/tags/123.html',
      ),
    );
    await expectLater(
      requests.api.search(_site('qinav'), '星空'),
      throwsA(isA<PhubException>()),
    );
    expect(requests.sent, hasLength(1));
  });

  const suggestion = '''
    <div class="item"><a href="/video/999.html" title="Unrelated video">
      <img src="/promo.jpg"><li class="title">热门推荐</li>
    </a></div>
  ''';
  for (final entry in {
    'qinav': '<h2>没有找到关于这个关键词的内容</h2>',
    'md91': '<h1>没有找到匹配数据</h1>',
    'ro85':
        '<div id="list_videos_videos_list_search_result_items"><div class="empty-content"></div></div>',
    'xnxx': '<div>No video match with this search.</div>',
    'tnaflix': '<i>No results</i>',
    'papalah': '<div class="no-record">查無結果</div>',
  }.entries) {
    test(
      '${entry.key} explicit empty state stops before recommendations or fallback requests',
      () async {
        final requests = _Requests((_) => _Page('${entry.value}$suggestion'));
        final results = await requests.api.search(_site(entry.key), 'missing');
        expect(results, isEmpty);
        expect(requests.sent, hasLength(1));
      },
    );
  }

  test(
    'xHamster uses all search state items, never 404 cards or side lists',
    () async {
      Map<String, Object> card(String id, String title) => {
        'pageURL': '/videos/$id',
        'title': title,
        'duration': 92,
        'thumbURL': '/$id.jpg',
      };
      final data = jsonEncode({
        'suggestions': [card('ignored', 'Beach suggestion')],
        'searchResult': {
          'videoThumbProps': [
            card('short', 'Coastal walk'),
            card('one', 'Beach "}" tour'),
            card('two', 'North beach'),
          ],
        },
      });
      final requests = _Requests(
        (r) => _Page(
          '<script>window.initials=$data;</script>',
          code: r.uri.path.contains('missing') ? 404 : 200,
        ),
      );
      final api = requests.api;
      final hits = await api.search(_site('xhamster'), 'beach');
      expect(hits.map((v) => v.title), ['Beach "}" tour', 'North beach']);
      expect(hits.first.duration, '1:32');
      expect(hits.last.thumb, 'https://fixture.test/two.jpg');
      expect(await api.search(_site('xhamster'), 'missing'), isEmpty);
    },
  );

  test(
    'XNXX takes title and time from one card and uses zero-based paging',
    () async {
      final requests = _Requests(
        (_) => const _Page('''
      <div id="content-thumbs" class="search-content-thumbs">
        <div class="thumb-block">
          <a href="/video-abc/ocean"><img data-src="https://fixture.test/ocean.jpg"></a>
          <a href="/uploader"><span class="name">Wrong title</span></a>
          <a href="/video-abc/ocean" title="Ocean view">Ocean view</a>
          <p class="metadata"><span class="right">14.4M</span>8min <span>1080p</span></p>
        </div>
      </div>
      <a href="/video-other/ocean" title="Ocean recommendation"></a>
    '''),
      );
      final hits = await requests.api.search(
        _site('xnxx'),
        'ocean view',
        page: 2,
      );
      expect(
        requests.sent.single.uri.toString(),
        contains('/search/ocean%20view/1'),
      );
      expect(hits.single.title, 'Ocean view');
      expect(hits.single.duration, '8:00');
      expect(hits.single.thumb, 'https://fixture.test/ocean.jpg');
    },
  );

  test(
    '85RO limits KVS parsing to the search block and honors its page parameters',
    () async {
      const card = '''<div class="item"><a href="/v/12345.html" title="城市之光">
       <img data-original="/img.jpg"><div class="duration">13:47</div>
    </a></div>''';
      final requests = _Requests(
        (_) => _Page('''
        ${card.replaceAll('12345', '45678')}
        <div id="list_videos_videos_list_search_result_items">$card</div>
    '''),
      );
      final hits = await requests.api.search(_site('ro85'), '城市', page: 3);
      expect(requests.sent.single.uri.queryParameters, {
        'from_videos': '3',
        'from_albums': '3',
      });
      expect(hits.single.url, endsWith('/v/12345.html'));
      expect(hits.single.duration, '13:47');
    },
  );

  test(
    'HuangGuo only returns the matching section, follows real pages and ignores guesses',
    () async {
      const promo = '<div data-track-id="11" data-track-title="推荐剧"></div>';
      final requests = _Requests(
        (r) => _Page(
          r.uri.path.endsWith('/2/')
              ? '''<section>$promo</section><div class="hg-search-results">
             <div data-track-id="77" data-track-title="海边漫步">
              <span class="hg-drama-card__episode">全12集</span></div></div>'''
              : '<div class="hg-search-empty-wrap"></div>$promo',
        ),
      );
      final api = HuangGuoApi(dio: requests.dio);
      final hits = await api.search('海边', page: 2);
      expect(hits.single.title, '海边漫步');
      expect(hits.single.badge, '全12集');
      expect(await api.search('空结果'), isEmpty);
      expect(requests.sent, hasLength(2));
    },
  );

  test(
    'PH excludes an unrelated title in the list and a matching title outside it',
    () async {
      String card(String id, String title) =>
          '''
      <a href="/view_video.php?viewkey=$id" title="$title">
        <img src="https://fixture.test/$id.jpg"><span class="bgEffect time">3:21</span>
      </a>''';
      final requests = _Requests(
        (req) => _Page(
          '''
      <ul id="videoListSearchResults">${card('one', 'Ocean waves')}${card('two', 'City skyline')}</ul>
      ${card('three', 'Ocean recommendation')}''',
          code: req.uri.queryParameters['page'] == '2' ? 404 : 200,
        ),
      );
      final api = PhubApi(dio: requests.dio);
      expect((await api.search('ocean')).single.viewkey, 'one');
      expect(await api.search('ocean', page: 2), isEmpty);
    },
  );

  test(
    'HuangGuo ignores unrelated in-grid promos for unmatched Latin input',
    () async {
      final requests = _Requests(
        (_) => const _Page(
          '<div class="hg-search-results">'
          '<div data-track-id="7" data-track-title="热门内容"></div>'
          '<div data-track-id="8" data-track-title="B612 星球"></div>'
          '</div>',
        ),
      );
      final api = HuangGuoApi(dio: requests.dio);
      expect(await api.search('qzxy123xyz'), isEmpty);
      expect((await api.search('B612')).single.title, 'B612 星球');
    },
  );

  test(
    'FANGSUNG sends its original Chinese keyword and reads the title and cover on a matching page',
    () async {
      final requests = _Requests(
        (r) => const _Page('''
      <a href="/a片/123/sunset"><div class="card bg-dark text-light">
        <img data-src="https://fixture.test/sunset.jpg"><h5 class="card-title">日落海岸</h5>
      </div></a>
    '''),
      );
      final list = await requests.api.search(
        SourceCatalog.fangsung,
        '海岸',
        page: 2,
      );
      expect(requests.sent.single.uri.pathSegments, ['a片', 'search']);
      expect(requests.sent.single.uri.queryParameters, {
        'query': '海岸',
        'page': '2',
      });
      expect(list.single.title, '日落海岸');
      expect(list.single.thumb, 'https://fixture.test/sunset.jpg');
    },
  );

  test(
    'RedTube requests the search endpoint and filters unrelated thumbnails on an accessible page',
    () async {
      String video(int id, String title) =>
          '''
      <div class="video_block_wrapper">
        <a class="video_link" href="/$id" title="$title">
          <img src="data:image/gif;base64,R0lGODlh" data-o_thumb="https://fixture.test/$id.jpg" />
        </a>
        <span class="video-properties tm_video_duration">13:48</span>
      </div>''';
      final requests = _Requests(
        (_) => _Page(
          video(12345678, 'Ocean waves') + video(44444444, 'River bank'),
        ),
      );
      final list = await requests.api.search(_site('redtube'), 'ocean');
      expect(requests.sent.first.uri.queryParameters, {
        'search': 'ocean',
        'page': '1',
      });
      expect(list.single.title, 'Ocean waves');
      expect(list.single.duration, '13:48');
      expect(list.single.thumb, 'https://fixture.test/12345678.jpg');
    },
  );

  test(
    'age verification and region responses never become empty searches or recommendations',
    () async {
      final blocked = _Requests(
        (_) => const _Page('Error 403 • Region Restricted', code: 403),
      );
      await expectLater(
        blocked.api.search(SourceCatalog.fangsung, '海岸'),
        throwsA(predicate((e) => e.toString().contains('403'))),
      );
      final gated = _Requests(
        (_) => const _Page('demand device-based verification'),
      );
      await expectLater(
        gated.api.search(_site('redtube'), 'ocean'),
        throwsA(predicate((e) => e.toString().contains('年龄验证'))),
      );
    },
  );

  test('XVideos stops at the first explicit no-match page', () async {
    final requests = _Requests(
      (_) => const _Page('No video match with this search.'),
    );
    expect(await XvideosApi(dio: requests.dio).search('not found'), isEmpty);
    expect(requests.sent, hasLength(1));
  });

  test('Kiiroo uses online search rooms only and paginates the snapshot',
      () async {
    final requests = _Requests((r) => _Page(jsonEncode({
          'models': [
            {'username': 'unrelated', 'isOnline': true},
          ],
          'modelSearch': {
            'searchString': 'kiiroo',
            'models': [
              {'username': 'offline_room', 'isOnline': false},
              {'username': 'ad_room', 'isOnline': true, 'isRecommended': true},
              for (var i = 0; i < 3; i++)
                {'username': 'room_$i', 'isOnline': true},
            ],
          },
        })));
    final api = requests.api;
    final site = SourceCatalog.stripchat;
    final first = await api.fetchFeed(site, tagId: 'kiiroo', limit: 2);
    final second = await api.fetchFeed(site, tagId: 'kiiroo', limit: 2, page: 2);
    expect(first.map((i) => i.url.split('/').last), ['room_0', 'room_1']);
    expect(second.single.url, endsWith('/room_2'));
    expect([...first, ...second].every((i) => i.duration == 'LIVE'), isTrue);
    expect(requests.sent.every((r) => r.uri.path == '/search/kiiroo'), isTrue);
  });

  test('Empty live results never fall through to links on a video page',
      () async {
    for (final type in ['chaturbate', 'stripchat']) {
      final requests = _Requests((r) => const _Page(
          '{"models":[],"rooms":[],"suggested":{"username":"ad_room","isOnline":true}}'));
      final site = _site(type);
      final items = await requests.api.fetchFeed(
        site, tagId: type == 'chaturbate' ? 'female' : 'girls',
      );
      expect(items, isEmpty);
      expect(requests.sent.every((r) => r.uri.path.startsWith('/api/') ||
          r.uri.path.startsWith('/affiliates/api/')), isTrue);
    }
  });

  test('Chaturbate uses one filtered page and excludes unrelated rooms',
      () async {
    final requests = _Requests((r) => const _Page('''
        {"rooms":[{"username":"room_a","gender":"f","tags":["asian"]},
        {"username":"rumor","gender":"f","tags":["misc"]},
        {"username":"room_b","gender":"f","room_subject":"#asian"},
        {"username":"elsewhere","gender":"c","tags":["asian"]}]}
        '''));
    final rooms = await requests.api.fetchFeed(
      _site('chaturbate'),
      tagId: 'asian',
      page: 2,
      exclude: {'https://fixture.test/room_a'},
    );
    expect(rooms.single.url, endsWith('/room_b'));
    expect(requests.sent.single.uri.queryParameters['hashtags'], 'asian');
    expect(requests.sent.single.uri.queryParameters['offset'], '40');
  });

  test('Chaturbate requires an actual HD label, not birthday or a username',
      () async {
    final requests = _Requests((r) {
      if (r.uri.queryParameters['limit'] == '90') {
        return const _Page('{"rooms":[{"username":"quality_room","room_subject":"Live 1080p!"}]}');
      }
      return const _Page('{"rooms":[{"username":"hd_channel","room_subject":"happy birthday!"}]}');
    });
    final api = requests.api;
    final site = _site('chaturbate');
    expect(SourceCatalog.chaturbateDirectoryTags.map((tag) => tag.id),
        isNot(contains('hd')));
    final rooms = await api.fetchFeed(site, tagId: 'hd');
    expect(rooms.single.url, endsWith('/quality_room'));
    expect(rooms.single.duration, 'LIVE');
    expect(await api.fetchFeed(site, tagId: 'outdoor'), isEmpty);
    int scans() => requests.sent.where(
        (r) => r.uri.queryParameters['limit'] == '90' &&
                !r.uri.queryParameters.containsKey('keywords')).length;
    expect(scans(), 5);
    expect(await api.fetchFeed(site, tagId: 'new'), isEmpty);
    expect(scans(), 5);
    api.cancelRequests();
    expect(await api.fetchFeed(site, tagId: 'outdoor'), isEmpty);
    expect(scans(), 10);
  });

  test(
    'Stripchat matches the active search state and ignores other model arrays, private and recommended rooms',
    () async {
      Map room(String name) => {
        'username': name,
        'isOnline': true,
        'isLive': true,
        'status': 'public',
        'previewUrlThumbSmall': 'https://fixture.test/$name.jpg',
      };
      final requests = _Requests((r) {
        final query = r.uri.pathSegments.last;
        final data = jsonEncode({
          'models': [room('promo')],
          'modelSearch': {
            'searchString': query,
            'hasSearchNoResults': query == 'missing',
            'models': [
              {...room('first_room'), 'displayName': 'Music } "session"'},
              {...room('private_room'), 'status': 'privateShow'},
              {...room('offline_room'), 'isOnline': false},
              {...room('paid_room'), 'isRecommended': true},
            ],
          },
        });
        return _Page('''<script>{"modelSearch":{"enabled":true}}
        {"modelSearch":{"searchString":"other","models":[{"username":"other_room"}]}}
        window.state=$data;</script>''');
      });
      final api = requests.api;
      final site = SourceCatalog.stripchat;
      final rooms = await api.search(site, '#live music');
      expect(
        requests.sent.single.uri.toString(),
        endsWith('/search/live%20music'),
      );
      expect(rooms.single.url, endsWith('/first_room'));
      expect(rooms.single.duration, 'LIVE');
      expect(rooms.single.title, 'Music } "session"');
      expect(rooms.single.thumb, endsWith('/first_room.jpg'));
      expect(await api.search(site, 'missing'), isEmpty);
      expect(await api.search(site, 'live music', page: 2), isEmpty);
      expect(requests.sent, hasLength(2));
    },
  );

  test(
    'Chaturbate uses keywords, matches names, subjects and tags in any gender, and rejects padding and locked rooms',
    () async {
      final requests = _Requests(
        (request) => _Page(
          jsonEncode({
            'total_count': 85,
            'rooms': [
              {'username': 'music_club', 'gender': 'm'},
              {
                'username': 'radio_host',
                'tags': ['music'],
                'gender': 'c',
              },
              {'username': 'concert', 'room_subject': 'Live Music'},
              {'username': 'music_locked', 'has_password': true},
              {'username': 'ignored', 'subject': 'news'},
              {'username': 'music_padded'},
            ],
            'suggestions': [
              {'username': 'music_promo'},
            ],
          }),
        ),
      );
      final rooms = await requests.api.search(
        SourceCatalog.chaturbate,
        '@music',
        page: 2,
      );
      expect(requests.sent.single.uri.queryParameters, {
        'keywords': 'music',
        'offset': '80',
        'limit': '80',
      });
      expect(rooms.map((v) => v.title), [
        'music_club',
        'radio_host',
        'concert',
      ]);
      expect(
        rooms.every((v) => v.duration == 'LIVE' && v.thumb != null),
        isTrue,
      );
    },
  );
}
