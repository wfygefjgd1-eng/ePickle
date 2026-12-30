import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:html/parser.dart' as html_parser;

import '../models/video_item.dart';
import '../utils/request_scope.dart';
import '../utils/http_client.dart';
import '../utils/http_headers.dart';
import 'mirror_ranker.dart';
import 'scrape_exception.dart';
import 'search_match.dart';
import 'source_catalog.dart';

/// XVideos list + detail (for feed kind "X").
class XvideosApi {
  static const _singleRequestTimeout = Duration(seconds: 10);
  // ---- Hoisted inline RegExp (precompiled once, reused per call/loop). ----
  static final _trailingSlashRe = RegExp(r'/$');
  // /best uses video-thumb-* and puts the time after the second link.
  // Split on the surrounding card, so deduplication doesn't discard its
  // title and duration with the repeated link to the same video.
  static final _cardBlockSplitRe = RegExp(
    r'''(?=<div\b[^>]*?\sid\s*=\s*["']video(?:_|-thumb-)[^"']+["'])''',
    caseSensitive: false,
  );
  static final _videoHrefSplitRe = RegExp(
    r'(?=href="(?:https?://(?:www\.)?xvideos\.(?:com|es|net))?/video\.[a-zA-Z0-9]+/)',
  );
  static final _videoPathSplitRe =
      RegExp(r'(?=href="/video\.[a-zA-Z0-9]+/)');
  static final _hrefRe = RegExp(
    r'href="(?:https?://(?:www\.)?xvideos\.(?:com|es|net))?(/video\.[a-zA-Z0-9]+/[^"#?\s]+)"',
  );
  static final _titleOnHrefRe = RegExp(
    r'href="(?:https?://(?:www\.)?xvideos\.(?:com|es|net))?/video\.[a-zA-Z0-9]+/[^"]+"[^>]*title="([^"]+)"',
  );
  static final _titleBeforeHrefRe = RegExp(
    r'title="([^"]+)"[^>]*href="(?:https?://(?:www\.)?xvideos\.(?:com|es|net))?/video\.[a-zA-Z0-9]+/',
  );
  static final _pTitleRe = RegExp(
    r'class="[^"]*title[^"]*"[^>]*>\s*<a[^>]*>([^<]{1,200})',
    caseSensitive: false,
  );
  static final _thumbRe = RegExp(
    r'data-src="((?:https?:)?//[^"]+)"|data-srcse="((?:https?:)?//[^"]+)"|data-idthumb="((?:https?:)?//[^"]+)"|data-thumb="((?:https?:)?//[^"]+)"|data-sfwthumb="((?:https?:)?//[^"]+)"|src="((?:https?:)?//[^"]+\.(?:jpg|jpeg|png|webp)[^"]*)"',
    caseSensitive: false,
  );
  static final _durRe = RegExp(
    r'class="duration"[^>]*>\s*([^<]+)',
    caseSensitive: false,
  );
  static final _videoIdRe = RegExp(r'/video\.([a-zA-Z0-9]+)');
  static final _titleNoiseRe = RegExp(r'title="([^"]{3,200})"');
  static final _htmlTagRe = RegExp(r'<[^>]+>');
  static final _whitespaceRe = RegExp(r'\s+');
  static final _trailingDurationRe = RegExp(r'\s+\d+\s*min\s*$');
  static final _setTitleSingleQuoteRe =
      RegExp(r"setVideoTitle\('((?:\\.|[^'\\])*)'\)");
  static final _setTitleDoubleQuoteRe =
      RegExp(r'setVideoTitle\("((?:\\.|[^"\\])*)"\)');
  static final _siteTitleSuffix = RegExp(
    r'\s+[-–—|]\s*xvideos(?:\.[a-z]+)?\s*$',
    caseSensitive: false,
  );
  static final _entity = RegExp(
    r'&(?:#\d{1,8}|#[xX][\da-fA-F]{1,8}|[a-zA-Z][\da-zA-Z]{1,31});',
  );

  static String _cleanTitle(String raw) {
    // Decode real entities only once. Literal angle brackets are title
    // content, not tags. Most titles need no HTML parsing at all.
    var value = raw;
    if (raw.contains('&') && _entity.hasMatch(raw)) {
      final text = html_parser.parseFragment(raw.replaceAll('<', '&lt;')).text;
      if (text != null && text.isNotEmpty) value = text;
    }
    return value.replaceAll(_whitespaceRe, ' ').trim();
  }

  static final _pageTagTitleRe = RegExp(
    r'<title>([^<]+)</title>',
    caseSensitive: false,
  );
  static final _setHlsSingleQuoteRe = RegExp(r"setVideoHLS\('([^']+)'\)");
  static final _setHlsDoubleQuoteRe = RegExp(r'setVideoHLS\("([^"]+)"\)');
  static final _setUrlHighSingleQuoteRe =
      RegExp(r"setVideoUrlHigh\('([^']+)'\)");
  static final _setUrlHighDoubleQuoteRe =
      RegExp(r'setVideoUrlHigh\("([^"]+)"\)');
  static final _setUrlLowSingleQuoteRe =
      RegExp(r"setVideoUrlLow\('([^']+)'\)");
  static final _setUrlLowDoubleQuoteRe =
      RegExp(r'setVideoUrlLow\("([^"]+)"\)');
  static final _setThumbSingleQuoteRe = RegExp(r"setThumbUrl\('([^']+)'\)");
  static final _setThumb169DoubleQuoteRe =
      RegExp(r'setThumbUrl169\("([^"]+)"\)');
  static final _setThumb169SingleQuoteRe =
      RegExp(r"setThumbUrl169\('([^']+)'\)");
  static final _videoJson = RegExp(
    r'''<script\b[^>]*\stype\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script\s*>''',
    caseSensitive: false,
    dotAll: true,
  );
  static final _fileQuality = RegExp(r'(?:^|[/._-])(\d{3,4})p\.mp4$');
  static final _durationIso = RegExp(
    r'^PT(?:(\d{1,5})H)?(?:(\d{1,5})M)?(?:(\d{1,5})(?:\.\d+)?S)?$',
  );

  XvideosApi({Dio? dio, CancelToken? cancelToken})
      : _requests = RequestScope(parent: cancelToken),
        _dio = dio ??
            AppHttpClient.create(
              headers: {
                ...AppHttpHeaders.browser,
                // Referer/Origin follow the current fastest mirror; they are
                // set per-request in the interceptor below.
                'Cookie': 'age_confirmed=1',
                'Accept-Language': 'en-US,en;q=0.9',
              },
            ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.headers['Referer'] = '$_base/';
          options.headers['Origin'] = _base;
          handler.next(options);
        },
      ),
    );
  }

  /// Fastest mirror base for xvideos (persistent cross-session ranking).
  String get _base => MirrorRanker.instance.preferredBase(SourceCatalog.xvideos);

  /// 手动换域名（长按卡片）时，所有发往 XV 家域名的请求改写到该域名。
  static const Set<String> _xvFamilyHosts = {
    'www.xvideos.com', 'xvideos.com', 'www.xvideos.es', 'xvideos.es',
    'www.xvideos.net', 'xvideos.net',
  };

  /// [url] 指向 XV 家域名且用户手动钉住了新域名时，返回改写到该域名后的
  /// URL（保留 path 与 query）；其余情况（未钉域名 / 解析失败 / 非家域名）
  /// 原样返回。
  String _rewriteBase(String url) {
    final override = MirrorRanker.instance.manualBase('xvideos');
    if (override == null || override.isEmpty) return url;
    final uri = Uri.tryParse(url);
    if (uri == null || !_xvFamilyHosts.contains(uri.host.toLowerCase())) {
      return url;
    }
    final base = override.replaceAll(_trailingSlashRe, '');
    final query = uri.hasQuery && uri.query.isNotEmpty ? '?${uri.query}' : '';
    return '$base${uri.path}$query';
  }

  final Dio _dio;
  RequestScope _requests;

  void cancelRequests([String reason = 'cancelled']) {
    final previous = _requests;
    _requests = RequestScope();
    previous.cancel(reason);
  }

  Future<String> _getHtml(String url) async {
    // 手动换域名：发往 XV 家域名的请求先改写到用户钉住的域名（未钉时原样
    // 返回），统计/计费按改写后的真实目标域名记录。
    url = _rewriteBase(url);
    // Record live outcomes into the ranker so a dead top mirror sinks instead
    // of being re-chosen on every request; cancellations (another mirror won a
    // race elsewhere) never count as failures.
    final base = Uri.tryParse(url)?.origin ?? _base;
    final watch = Stopwatch()..start();
    try {
      final html = await _getHtmlOnce(url);
      MirrorRanker.instance.onFetchOutcome(
        SourceCatalog.xvideos.id,
        base,
        ok: true,
        ms: watch.elapsedMilliseconds,
      );
      return html;
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) {
        rethrow;
      }
      MirrorRanker.instance.onFetchOutcome(
        SourceCatalog.xvideos.id,
        base,
        ok: false,
        ms: watch.elapsedMilliseconds,
      );
      rethrow;
    }
  }

  /// Fetch [buildUrl] against every mirror in ranked order: a non-cancel
  /// failure moves to the next mirror (each failure already demotes that
  /// mirror via [_getHtml]'s outcome feedback, so the NEXT request starts
  /// with the healthier survivor). Cancellations propagate immediately.
  /// Returns the winning html together with the origin that actually served
  /// it (parsers relativize URLs against it). With a manual pin active every
  /// candidate rewrites to the same pinned URL, so candidates are deduped by
  /// rewritten URL: previously the identical address was refetched once per
  /// candidate and each failure was recorded against the pinned host again —
  /// one logical request alone maxed out the failStreak and wrongly branded
  /// the pinned mirror failing.
  Future<({String html, String base})> _getHtmlWithFailover(
    String Function(String base) buildUrl, {
    List<String>? mirrors,
  }) async {
    final bases = mirrors ??
        MirrorRanker.instance.rankedMirrors(SourceCatalog.xvideos);
    if (bases.isEmpty) bases.addAll(SourceCatalog.xvideos.mirrors);
    Object? lastError;
    final seen = <String>{};
    for (final base in bases) {
      final url = _rewriteBase(buildUrl(base));
      if (!seen.add(url)) continue;
      try {
        final html = await _getHtml(url);
        return (html: html, base: _originOf(url));
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        lastError = e;
      }
    }
    throw lastError ?? PhubException('请求失败');
  }

  /// Never-throws origin of [url] ('scheme://host[:port]'); falls back to the
  /// preferred catalog base when [url] cannot be parsed.
  String _originOf(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return _base;
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port';
  }

  Future<String> _getHtmlOnce(String url) async {
    final requests = _requests;
    final token = requests.acquire();
    final Response<String> res;
    try {
      res = await _dio
          .get<String>(
            url,
            cancelToken: token,
            options: Options(
              responseType: ResponseType.plain,
              headers: {
                'Accept':
                    'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              },
            ),
          )
          .timeout(_singleRequestTimeout);
    } on TimeoutException {
      if (!token.isCancelled) token.cancel('request timeout');
      AppHttpClient.markProxySuspect();
      rethrow;
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        AppHttpClient.markProxySuspect();
      }
      rethrow;
    } finally {
      requests.release(token);
    }
    final status = res.statusCode ?? 0;
    if (status == 401 || status == 403) {
      throw PhubException('访问被拒绝 ($status)，请检查网络环境');
    }
    if (status == 404) {
      throw PhubException('页面不存在 (404)');
    }
    if (status == 408) throw PhubException('源站请求超时 (408)');
    if (status == 429) throw PhubException('请求过于频繁 (429)，请稍后重试');
    if (status < 200 || status >= 400) {
      throw PhubException('源站返回异常状态 ($status)');
    }
    if (res.data == null || res.data!.isEmpty) {
      throw PhubException('空响应');
    }
    return res.data!;
  }

  /// Keyword search. XVideos uses p=0 for first page.
  Future<List<VideoItem>> search(String query, {int page = 1}) async {
    final raw = query.trim();
    if (raw.isEmpty) return [];
    // Prefer + for spaces (site search form); also try %20.
    final qPlus = Uri.encodeQueryComponent(raw).replaceAll('%20', '+');
    final qPct = Uri.encodeComponent(raw);
    final p = (page - 1).clamp(0, 999);
    // Only ?k= forms work; /search/<kw> currently 404s.
    // Faster mirrors first (persistent ranking; the catalog always supplies
    // at least one, so no hardcoded fallback list is needed here).
    final bases = <String>[
      ...MirrorRanker.instance.rankedMirrors(SourceCatalog.xvideos),
    ];
    if (bases.isEmpty) {
      // Defensive only — the catalog always supplies mirrors.
      bases.addAll(SourceCatalog.xvideos.mirrors);
    }
    final urls = <String>[];
    for (final b in bases) {
      if (p == 0) {
        urls.addAll([
          '$b/?k=$qPlus',
          '$b/?k=$qPct',
          '$b/?k=$qPlus&sort=relevance',
          '$b/?k=$qPlus&sort=relevance&datef=alltime',
        ]);
      } else {
        urls.addAll([
          '$b/?k=$qPlus&p=$p',
          '$b/?k=$qPct&p=$p',
          '$b/?k=$qPlus&p=$p&sort=relevance',
          '$b/?k=$qPlus&p=$p&sort=relevance&datef=alltime',
        ]);
      }
    }
    // 手动钉域名时，不同 base 的同形状 URL 会改写成同一个地址——按改写后
    // 的 URL 去重（保持原顺序），避免同一地址被反复请求、同一次失败按候选
    // 数重复计入域名排名。(_getHtml 内部还会再改写一次，幂等无害。)
    final uniqueUrls = <String>{
      for (final u in urls) _rewriteBase(u),
    }.toList();
    Object? lastErr;
    for (final url in uniqueUrls) {
      try {
        final html = await _getHtml(url);
        if (html.contains('No video match with this search') ||
            html.contains('(No result)')) {
          return [];
        }
        final list = _parseList(
          html,
          <String>{},
          base: _originOf(url),
        );
        if (list.isNotEmpty) return SearchMatch(raw).order(list, literalOnly: true);
        // Empty parse on a valid search page → try next shape/mirror.
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        lastErr = e;
        continue;
      }
    }
    if (lastErr != null) throw lastErr;
    return [];
  }

  Future<List<VideoItem>> fetchFeed({
    int limit = 40,
    Set<String>? exclude,
    int maxUrls = 8,
  }) async {
    final rng = Random();
    final keywords = [
      'asian',
      'japanese',
      'chinese',
      'korean',
      'thai',
      'milf',
      'teen',
      'amateur',
    ];
    // URL *patterns* (base injected per mirror by _getHtmlWithFailover), so a
    // dead top mirror fails over to the next ranked one instead of killing
    // the whole feed.
    final patterns = <String>[
      '/',
      '/?k=asian',
      '/best',
    ];
    for (final k in keywords) {
      final p = rng.nextInt(20);
      patterns.add(
        p == 0
            ? '/?k=$k'
            : '/?k=$k&p=$p',
      );
    }
    final ordered = [...patterns]..shuffle(rng);

    final seen = <String>{...?exclude};
    final results = <VideoItem>[];
    var tried = 0;
    var failCount = 0;
    final concurrency = maxUrls <= 2 ? 2 : 3;
    final hardTimeout = maxUrls <= 2
        ? const Duration(seconds: 14)
        : const Duration(seconds: 24);

    Future<void> runBatches() async {
      for (var i = 0; i < ordered.length && tried < maxUrls;) {
        if (results.length >= limit) break;
        final batchUrls = <String>[];
        while (batchUrls.length < concurrency &&
            i < ordered.length &&
            tried < maxUrls) {
          batchUrls.add(ordered[i]);
          i++;
          tried++;
        }
        final pages = await Future.wait(
          batchUrls.map((u) async {
            try {
              return await _getHtmlWithFailover((b) => '$b$u');
            } catch (e) {
              if (e is DioException && CancelToken.isCancel(e)) rethrow;
              failCount++;
              return null;
            }
          }),
        );
        for (var j = 0; j < pages.length; j++) {
          final fetched = pages[j];
          if (fetched == null) continue;
          results.addAll(
            _parseList(
              fetched.html,
              seen,
              // _getHtmlWithFailover already returns an origin.
              base: fetched.base,
            ),
          );
          if (results.length >= limit) break;
        }
        if (results.length >= (limit < 12 ? limit : 8)) break;
      }
    }

    try {
      await runBatches().timeout(hardTimeout);
    } on TimeoutException {
      if (results.isEmpty) {
        throw PhubException(
          '抓取超时。可：设置→重新检测代理，或开 TUN/VPN',
        );
      }
    }
    // 只有全部请求都失败才报"无法访问源站"：空结果也可能只是抓到的
    // 全是已看过的条目（信息流失速），不是网络问题。
    if (results.isEmpty && tried > 0 && failCount == tried) {
      throw PhubException(
        '无法访问源站（$failCount/$tried 失败）。'
        '系统未代理时请开 TUN，或设置里填写/检测代理',
      );
    }
    results.shuffle(rng);
    if (results.length > limit) return results.sublist(0, limit);
    return results;
  }

  List<VideoItem> _parseList(String html, Set<String> seen, {String? base}) {
    final itemBase = base ?? _base;
    final out = <VideoItem>[];
    final blocks = html.split(_cardBlockSplitRe);
    Iterable<String> iterable;
    if (blocks.length > 1) {
      iterable = blocks.skip(1);
    } else {
      // Fallback: split on video hrefs (new layout / search pages / mirrors)
      iterable = html.split(_videoHrefSplitRe);
      if (iterable.length <= 1) {
        iterable = html.split(_videoPathSplitRe);
      }
    }

    for (final chunk in iterable) {
      final hm = _hrefRe.firstMatch(chunk);
      if (hm == null) continue;
      final path = hm.group(1)!;
      final idM = _videoIdRe.firstMatch(path);
      final id = idM?.group(1) ?? path;
      if (!seen.add(id)) continue;

      String? title;
      final tLink = _titleOnHrefRe.firstMatch(chunk);
      final tTitleFirst = _titleBeforeHrefRe.firstMatch(chunk);
      if (tLink != null) {
        title = tLink.group(1);
      } else if (tTitleFirst != null) {
        title = tTitleFirst.group(1);
      } else {
        for (final m in _titleNoiseRe.allMatches(chunk)) {
          final c = m.group(1)!;
          final low = c.toLowerCase();
          if (low.contains('toggle') ||
              low.contains('logo') ||
              low.contains('menu') ||
              low.contains('search') ||
              low.contains('settings') ||
              low == 'xvideos' ||
              low.contains('xvideos.com')) {
            continue;
          }
          title = c;
          break;
        }
      }
      if (title == null || title.length < 2) {
        final pTitle = _pTitleRe.firstMatch(chunk);
        if (pTitle != null) {
          title = pTitle
              .group(1)!
              .replaceAll(_htmlTagRe, ' ')
              .replaceAll(_whitespaceRe, ' ')
              .trim();
        }
      }
      if (title == null || title.length < 2) {
        // Trailing slash on /video.123/slug/ yields an empty last segment —
        // strip it before splitting so untitled cards aren't dropped.
        final slashless = path.endsWith('/')
            ? path.substring(0, path.length - 1)
            : path;
        final slug = slashless.split('/').last.replaceAll('_', ' ').trim();
        if (slug.length >= 2) title = slug;
      }
      if (title == null || title.length < 2) continue;
      title = _cleanTitle(title);
      // Strip trailing duration text accidentally captured in anchor body.
      title = title.replaceAll(_trailingDurationRe, '').trim();
      if (title.length < 2) continue;

      String? thumb;
      final tm = _thumbRe.firstMatch(chunk);
      if (tm != null) {
        thumb = tm.group(1) ??
            tm.group(2) ??
            tm.group(3) ??
            tm.group(4) ??
            tm.group(5) ??
            tm.group(6);
      }
      if (thumb != null && thumb.startsWith('//')) {
        thumb = 'https:$thumb';
      }

      var duration = '-';
      final dm = _durRe.firstMatch(chunk);
      if (dm != null) {
        final d = dm.group(1)!.trim();
        if (d.isNotEmpty) duration = d;
      }

      out.add(VideoItem(
        // Detail URL stays on the mirror that actually served the card, so a
        // tap continues on the same fast route instead of hopping back to the
        // primary host.
        url: '$itemBase$path',
        title: title,
        duration: duration,
        thumb: thumb,
      ));
    }
    return out;
  }

  // The current player uses setupVideo() and publishes its main MP4 in
  // VideoObject. Related clips and previews occur elsewhere on the same page.
  static VideoDetail? _publishedVideo(String url, String html, String title) {
    if (!html.contains('html5player.setupVideo(')) return null;
    for (final script in _videoJson.allMatches(html)) {
      final Object? data;
      try {
        data = jsonDecode(script[1]!);
      } on FormatException {
        continue;
      }
      if (data is! Map<String, dynamic> ||
          data['@type'] != 'VideoObject' ||
          data['isAccessibleForFree'] == false ||
          data['requiresSubscription'] == true) {
        continue;
      }
      final source = data['contentUrl'];
      if (source is! String) continue;
      final link = source.trim().replaceAll('&amp;', '&');
      final uri = Uri.tryParse(link);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          !(uri.host == 'xvideos-cdn.com' ||
              uri.host.endsWith('.xvideos-cdn.com'))) {
        continue;
      }
      final path = uri.path.toLowerCase();
      if (!path.endsWith('.mp4') ||
          path.contains('preview') ||
          path.contains('trailer')) {
        continue;
      }
      final height = int.tryParse(_fileQuality.firstMatch(path)?[1] ?? '') ?? 0;
      final time = _durationIso.firstMatch(data['duration']?.toString() ?? '');
      int unit(int index) => int.tryParse(time?[index] ?? '') ?? 0;
      final name = data['name'];
      final images = data['thumbnailUrl'];
      final thumb = (images is List ? images : [images])
          .whereType<String>()
          .where((s) => s.startsWith('https://'))
          .firstOrNull;
      return VideoDetail(
        url: url,
        title: name is String && name.trim().isNotEmpty
            ? _cleanTitle(name)
            : title,
        durationSec: unit(1) * 3600 + unit(2) * 60 + unit(3),
        thumb: thumb,
        streams: [StreamQuality(width: 0, height: height, url: link)],
      );
    }
    return null;
  }

  Future<VideoDetail> getVideoDetail(String url) async {
    final html = await _getHtml(url);
    final titleM = _setTitleSingleQuoteRe.firstMatch(html) ??
        _setTitleDoubleQuoteRe.firstMatch(html);
    var title = _cleanTitle(
      (titleM?.group(1) ?? '').replaceAll(r"\'", "'").replaceAll(r'\"', '"'),
    );
    if (title.isEmpty) {
      final text = _pageTagTitleRe.firstMatch(html)?.group(1) ?? '';
      title = _cleanTitle(text).replaceFirst(_siteTitleSuffix, '').trim();
      if (title.isEmpty) title = url;
    }

    final streams = <StreamQuality>[];
    final hls = _setHlsSingleQuoteRe.firstMatch(html) ??
        _setHlsDoubleQuoteRe.firstMatch(html);
    if (hls != null) {
      streams.add(StreamQuality(width: 1280, height: 720, url: hls.group(1)!));
    }
    final high = _setUrlHighSingleQuoteRe.firstMatch(html) ??
        _setUrlHighDoubleQuoteRe.firstMatch(html);
    if (high != null) {
      streams.add(StreamQuality(width: 640, height: 360, url: high.group(1)!));
    }
    final low = _setUrlLowSingleQuoteRe.firstMatch(html) ??
        _setUrlLowDoubleQuoteRe.firstMatch(html);
    if (low != null) {
      streams.add(StreamQuality(width: 426, height: 240, url: low.group(1)!));
    }
    if (streams.isEmpty) {
      final published = _publishedVideo(url, html, title);
      if (published != null) return published;
      throw PhubException('无法解析 X 视频地址');
    }
    streams.sort((a, b) => b.pixels.compareTo(a.pixels));

    final thumbM = _setThumbSingleQuoteRe.firstMatch(html) ??
        _setThumb169DoubleQuoteRe.firstMatch(html) ??
        _setThumb169SingleQuoteRe.firstMatch(html);

    return VideoDetail(
      url: url,
      title: title.isEmpty ? url : title,
      durationSec: 0,
      thumb: thumbM?.group(1),
      streams: streams,
    );
  }
}
