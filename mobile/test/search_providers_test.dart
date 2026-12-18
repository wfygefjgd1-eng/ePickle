import 'dart:convert';

import 'package:dio/dio.dart';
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
