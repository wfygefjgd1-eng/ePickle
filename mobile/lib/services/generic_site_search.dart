part of 'generic_site_api.dart';

/// Read one state object out of a script without decoding the rest of the
/// page. Braces and escaped quotes in titles do not terminate the object.
Map? _jsonObjectAt(String body, int start) {
  if (start < 0 || start >= body.length || body.codeUnitAt(start) != 123) {
    return null;
  }
  var depth = 0;
  var quoted = false;
  for (var i = start; i < body.length; i++) {
    final code = body.codeUnitAt(i);
    if (quoted && code == 92) {
      i++;
    } else if (code == 34) {
      quoted = !quoted;
    } else if (!quoted && code == 123) {
      depth++;
    } else if (!quoted && code == 125 && --depth == 0) {
      try {
        final result = jsonDecode(body.substring(start, i + 1));
        if (result is Map) return result;
      } on FormatException {
        return null;
      }
      return null;
    }
  }
  return null;
}

extension _SiteSearch on GenericSiteApi {
  static final _modelSearch = RegExp(r'"modelSearch"\s*:\s*\{');
  static final _roomPrefix = RegExp(r'^[@#]+');

  Future<List<VideoItem>> _searchRooms(
    SiteDef site,
    String query,
    int page,
    DateTime deadline,
  ) async {
    final q = query.replaceFirst(_roomPrefix, '').trim();
    if (q.isEmpty) return [];
    if (site.isStripchat && page > 1) return [];
    if (!site.isStripchat && !site.isChaturbate) {
      throw PhubException('${site.name} 暂不支持直播搜索');
    }
    const count = 80;
    final offset = (page - 1) * count;
    final term = SearchMatch(q);
    List? roomsFrom(String body) {
      if (site.isStripchat) {
        // There are multiple independent "models" arrays, including popular
        // rooms and a modelSearch configuration object with no results.
        for (final mark in _modelSearch.allMatches(body)) {
          final state = _jsonObjectAt(body, mark.end - 1);
          if (state == null ||
              state['searchString']?.toString().trim().toLowerCase() !=
                  q.toLowerCase()) {
            continue;
          }
          if (state['hasFailed'] == true ||
              state['isPending'] == true ||
              state['wasSearchResultsLoaded'] == false) {
            continue;
          }
          if (state['hasSearchNoResults'] == true) return [];
          final models = state['models'];
          if (models is List) return models;
        }
        return null;
      }

      dynamic data;
      try {
        data = jsonDecode(body);
      } on FormatException {
        return null;
      }
      if (data is! Map || data['rooms'] is! List) return null;
      final rooms = data['rooms'] as List;
      final total = int.tryParse('${data['total_count']}');
      final limit = total == null
          ? rooms.length
          : (total - offset).clamp(0, rooms.length);
      // This endpoint accepts unknown parameters and returns the home feed.
      // Even with keywords, a short page can be padded with suggestions.
      return rooms.take(limit).whereType<Map>().where((room) {
        final values = [
          for (final field in const [
            'username',
            'display_name',
            'room_subject',
            'subject',
            'tags',
            'room_tags',
            'location',
            'country',
          ])
            if (room[field] != null) room[field],
        ];
        return term.matches(values.join(' '));
      }).toList();
    }

    final parsed = <String, List?>{};
    final result = await _fetchPageWithMirrors(
      site,
      site.isStripchat
          ? (b) => '$b/search/${Uri.encodeComponent(q)}'
          : (b) =>
                '$b/api/ts/roomlist/room-list/?limit=$count&offset=$offset&keywords=${Uri.encodeQueryComponent(q)}',
      deadline: deadline,
      search: true,
      accept: (body, _) =>
          parsed.putIfAbsent(body, () => roomsFrom(body)) != null,
    );
    return _parseLiveModels(
      parsed[result.html],
      result.base,
      <String>{},
      site,
      search: true,
    );
  }

  static final _tagLocation = RegExp(r'^/tags/(\d+)\.html$');

  /// The keyword form is POST-only. A GET at the very same URL is a
  /// recommendation feed. Follow only the numeric tag on the same origin.
  Future<List<VideoItem>> _searchQinav(
    SiteDef site,
    String query,
    int page,
    DateTime deadline,
  ) async {
    final epoch = _cancelEpoch;
    final bases = {..._ranker.rankedMirrors(site), ..._mirrorsFor(site)};
    Object? lastError;
    for (final mirror in bases) {
      if (_cancelEpoch != epoch) throw _cancelError('');
      final base = mirror.replaceFirst(GenericSiteApi._reSlashEnd, '');
      final url = '$base/?module=tags&action=keyword';
      final origin = Uri.parse(url).origin;
      final requests = _activeRequests;
      final token = requests.acquire();
      final watch = Stopwatch()..start();
      final cookie = _cookieHeader(origin);
      try {
        final response = await _dio
            .post<String>(
              url,
              data: {'keyword': query},
              cancelToken: token,
              options: Options(
                contentType: Headers.formUrlEncodedContentType,
                responseType: ResponseType.plain,
                followRedirects: false,
                validateStatus: (code) =>
                    code != null && code >= 200 && code < 400,
                headers: {
                  ...AppHttpHeaders.browserFor(base),
                  'Referer': '$base/',
                  'Origin': origin,
                  if (cookie != null) 'Cookie': cookie,
                },
              ),
            )
            .timeout(_requestBudget(deadline));
        if (_cancelEpoch != epoch || token.isCancelled) throw _cancelError(url);
        _storeCookies(origin, response.headers);
        var html = response.data ?? '';
        final location = response.headers.value('location');
        if (location != null && [301, 302, 303].contains(response.statusCode)) {
          final uri = Uri.parse(url).resolve(location);
          final tag = _tagLocation.firstMatch(uri.path)?.group(1);
          if (uri.origin != origin || tag == null || uri.userInfo.isNotEmpty) {
            throw PhubException('QinAV 搜索跳转地址无效');
          }
          final suffix = page > 1 ? '-$page' : '';
          html = await _getHtml(
            '$origin/tags/$tag$suffix.html',
            headers: {...AppHttpHeaders.browserFor(base), 'Referer': '$base/'},
            cancelToken: token,
            timeout: _requestBudget(deadline),
            search: true,
          );
          if (html.isEmpty && page > 1) return [];
        } else if (html.contains('没有找到关于') || html.contains('请输入关键词')) {
          _recordMirror(site, base, watch);
          return [];
        } else {
          throw PhubException('QinAV 未返回搜索标签');
        }
        final items = _parseQinavList(html, base, <String>{});
        if (items.isEmpty || _isBlockedHtml(html)) {
          throw PhubException('QinAV 搜索结果结构不匹配');
        }
        _recordMirror(site, base, watch);
        return SearchMatch(query).order(items);
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        if (e is TimeoutException && !token.isCancelled) {
          token.cancel('search timeout');
        }
        _recordMirror(site, base, watch, error: e);
        lastError = e;
        if (DateTime.now().isAfter(deadline)) break;
      } finally {
        requests.release(token);
      }
    }
    if (lastError != null) throw lastError;
    throw PhubException('QinAV 未配置可用的搜索地址');
  }

  static final _xhamsterDirectory = RegExp(
    r'"(?:trendingVideoListProps|videoListProps)"\s*:\s*\{',
  );

  /// A category may render just five links while the page data contains
  /// the full list. Do not include the separate short clips or suggestions.
  List<VideoItem>? _xhamsterCards(
    String body,
    String base,
    SiteDef site,
    RegExp markerPattern,
  ) {
    for (final marker in markerPattern.allMatches(body)) {
      final state = _jsonObjectAt(body, marker.end - 1);
      final videos = state?['videoThumbProps'];
      if (videos is! List) continue;
      if (videos.isEmpty) return [];
      final items = <VideoItem>[];
      final seen = <String>{};
      for (final video in videos.whereType<Map>()) {
        final url = video['pageURL'];
        final title = video['title'];
        if (url is! String ||
            title is! String ||
            title.trim().isEmpty ||
            !_looksLikeVideoPath(url, site) ||
            !seen.add(url)) {
          continue;
        }
        final seconds = int.tryParse('${video['duration']}') ?? 0;
        final thumb = video['thumbURL'] ?? video['imageURL'];
        items.add(
          VideoItem(
            url: _abs(base, url),
            title: _cleanTitle(title),
            duration: seconds > 0 ? _formatDurationLabel(seconds) : '-',
            thumb: _normalizeThumbUrl(thumb is String ? thumb : null, base),
          ),
        );
      }
      if (items.isNotEmpty) return items;
    }
    return null;
  }

  /// The same card layout appears in category pages and search results.
  /// Only read fields inside one card and its designated results container.
  List<VideoItem> _gridCards(dom.Element root, String base, SiteDef site) {
    final parser = site.parserId ?? site.id;
    final selector = switch (parser) {
      'xnxx' => '.thumb-block',
      'ro85' => '.item',
      'papalah' => '.col-md-3',
      _ => '.col-xs-6',
    };
    final items = <VideoItem>[];
    for (final card in root.querySelectorAll(selector)) {
      final links = card
          .querySelectorAll('a[href]')
          .where((a) => _looksLikeVideoPath(a.attributes['href']!, site));
      final link =
          links.where((a) => a.attributes.containsKey('title')).firstOrNull ??
          links.firstOrNull;
      if (link == null) continue;
      final image = card.querySelector('img');
      final title =
          [
            link.attributes['title'],
            card.querySelector('.video-title, .v-name, .title')?.text,
            image?.attributes['alt'],
            link.text,
          ].whereType<String>().firstWhere(
            (text) => text.trim().isNotEmpty,
            orElse: () => '',
          );
      if (title.trim().length < 2 || _isJunkTitle(title)) continue;
      final thumb =
          image?.attributes['data-src'] ??
          image?.attributes['data-original'] ??
          image?.attributes['src'];
      final meta =
          card.querySelector(
            '.metadata, .duration, .v-duration, .video-duration',
          ) ??
          card.querySelector('.thumb-icon');
      // XNXX shows views like "14.4M" in the duration container.
      meta?.querySelector('.right')?.remove();
      final duration = _extractDurationLabel(meta?.text ?? '');
      items.add(
        VideoItem(
          url: _abs(base, link.attributes['href']!),
          title: _cleanTitle(title),
          duration: duration ?? '-',
          thumb: _normalizeThumbUrl(thumb, base),
        ),
      );
    }
    return items;
  }

  List<VideoItem>? _categoryCards(String body, String base, SiteDef site) {
    switch (site.parserId ?? site.id) {
      case 'xhamster':
        return _xhamsterCards(body, base, site, _xhamsterDirectory);
      case 'tnaflix':
        // The first cover uses src, the others use data-src. The thumbnail
        // and title links for a result are siblings inside the same column.
        final grid = html_parser.parse(body).querySelector('.row.video-list');
        return grid == null ? null : _gridCards(grid, base, site);
      case 'ro85':
        final root = html_parser
            .parse(body)
            .querySelector(r'[id^="list_videos_"][id$="_items"]');
        // Six permanently repeated header links are not category results.
        if (root == null) return [];
        return _gridCards(root, base, site);
      default:
        return null;
    }
  }

  static final _xhamsterResults = RegExp(r'"searchResult"\s*:\s*\{');
  static final _nothing = RegExp(
    r'No video match with this search|>\s*No results[.!]?\s*<|没有找到匹配数据|沒有找到關於|没有找到关于',
    caseSensitive: false,
  );

  List<VideoItem>? _parseSearchPage(
    String body,
    String base,
    SiteDef site,
    String query,
    int page,
  ) {
    final parser = site.parserId ?? site.id;
    if (body.isEmpty) return page > 1 || parser == 'xhamster' ? [] : null;
    if (_nothing.hasMatch(body)) return [];
    final match = SearchMatch(query);
    if (parser == 'xhamster') {
      final videos = _xhamsterCards(body, base, site, _xhamsterResults);
      if (videos != null) return match.order(videos, literalOnly: true);
    }

    // Limit parsing to the provider's actual search region. Site headers,
    // recommendations and "nothing found" pages reuse the very same cards.
    final scope = switch (parser) {
      'ro85' => '#list_videos_videos_list_search_result_items',
      'papalah' => '#home-outer',
      'xhamster' => '.search-results',
      'xnxx' => '#content-thumbs',
      'tnaflix' => '.row.video-list',
      'md91' => '.detail_right_div',
      _ => null,
    };
    var html = body;
    if (scope != null) {
      final document = html_parser.parse(body);
      if (parser == 'papalah' && document.querySelector('.no-record') != null) {
        return [];
      }
      final root = document.querySelector(scope);
      if (root != null) {
        if (root.querySelector('.empty-content') != null) return [];
        if (parser == 'xnxx' ||
            parser == 'ro85' ||
            parser == 'papalah' ||
            parser == 'tnaflix') {
          final items = _gridCards(root, base, site);
          if (items.isNotEmpty) {
            return match.order(
              items,
              literalOnly: parser == 'xnxx' || parser == 'tnaflix',
            );
          }
        }
        html = root.outerHtml;
      } else if (parser == 'ro85' ||
          parser == 'papalah' ||
          parser == 'xhamster') {
        return null;
      }
    }

    final items = _parseSearchResponse(html, base, <String>{}, site);
    if (items.isEmpty) return null;
    return match.order(
      items,
      literalOnly: const {
        'xhamster',
        'xnxx',
        'tnaflix',
        'redtube',
        'hotsextube',
        'generic_vod',
      }.contains(parser),
    );
  }
}
