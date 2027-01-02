import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../models/video_item.dart';
import '../utils/request_scope.dart';
import '../utils/des_ecb.dart';
import '../utils/http_client.dart';
import '../utils/http_headers.dart';
import '../utils/native_browser_http.dart';
import 'langmei_api.dart';
import 'phub_api.dart';
import 'mirror_ranker.dart';
import 'search_match.dart';
import 'source_catalog.dart';

part 'generic_site_search.dart';

/// Keeps the HTTP status available after native/browser fallback attempts.
/// A plain error string is too easy to lose or misclassify.
class _MirrorHttpException implements Exception {
  const _MirrorHttpException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

/// Generic HTML scraper with mirror failover for tube / JAV-style sites.
class GenericSiteApi {
  static const _requestTimeout = Duration(seconds: 10);
  static const _feedResolveTimeout = Duration(seconds: 16);
  static const _searchResolveTimeout = Duration(seconds: 14);
  static const _detailResolveTimeout = Duration(seconds: 20);

  // ---- 预编译正则（热路径提速）----
  // 这些正则原本在各解析函数里逐调用/逐卡/逐 URL 现场构造，单页 feed 会
  // 触发数百至上千次 RegExp 构造；提为 static final 一次编译常驻，行为
  // 完全不变。命名前缀 _re。
  static final _reJableVideo1 = RegExp(r'/videos?/[^/]+/?');
  static final _reJableVideo2 = RegExp(r'/[a-z0-9]+-[a-z0-9-]+/?$');
  static final _reMissavId = RegExp(r'/[a-z]{2,12}-?\d{2,5}');
  static final _reMissavTail = RegExp(r'/(dm\d+/)?[a-z0-9-]+/?$');
  static final _reJavFamily1 = RegExp(r'/(jav|video|movie|watch)/');
  static final _reJavFamily2 = RegExp(r'/[a-z]{2,10}-?\d{2,5}');
  // PornBest 分类标签 id（'c23' / 'c9' …）→ 路径 /c/{id}?page=N。
  static final _rePbCategory = RegExp(r'^c\d+$');
  // PornBest 视频卡 = /{纯数字别名}（2026-10-30 实证 /793507 等 47 卡）。
  static final _rePbVideoPath = RegExp(r'^/\d{4,7}$');
  static final _re7mmtvContent = RegExp(r'chinese_content/\d+/');
  static final _re7mmtvHtml = RegExp(r'_\d+\.html');
  static final _reSpankVideo1 = RegExp(r'/[a-z0-9-]+/video/');
  static final _reSpankVideo2 = RegExp(r'/\d+/video/');
  static final _reSpankPlay = RegExp(r'/[a-z0-9]{4,12}/play/');
  static final _reYoupornId = RegExp(r'/\d{5,}');
  static final _reRedtubeBare = RegExp(r'^/\d{6,}$');
  // TNAFlix 详情页固定以 /video{数字ID} 结尾；旧规则 /[^/]+/\d+ 会把
  // /featured/2 这类分页链接当成视频卡，播放时自然找不到媒体地址。
  static final _reTnaflixPair = RegExp(r'/video\d+', caseSensitive: false);
  static final _reFreepornVideo = RegExp(r'/video[s./]');
  static final _reOur55Card = RegExp(r'/video/[a-f0-9]{32}\.html');
  static final _reUsername = RegExp(r'^[a-zA-Z0-9_-]{3,60}$');
  static final _reGenericV = RegExp(r'/v/\d');
  static final _reGenericWatch = RegExp(r'/watch');
  static final _reWatchSlash = RegExp(r'/watch/');
  static final _reGenericViewVideo = RegExp(r'/view_video');
  static final _reGenericEmbed = RegExp(r'/embed/');
  static final _reGenericMoviesClips = RegExp(r'/(movies?|clips?)/');
  static final _reGenericId4 = RegExp(r'/\d{4,}/');
  static final _reGenericDashedId = RegExp(r'/[a-z]{2,10}-\d{2,5}');
  static final _reGenericUncensored = RegExp(r'/(uncensored|censored)/');
  static final _reLiveBarePath = RegExp(r'/[^/]{3,40}/?$');
  static final _reXhamsterMovies = RegExp(r'/movies/\d+');
  static final _reXnxxVideo = RegExp(r'/video-[a-z0-9]+/');
  static final _reVideoPathSlash = RegExp(r'/video');
  static final _reSlashEnd = RegExp(r'/$');
  static final _reWhitespace = RegExp(r'\s+');
  static final _reImageExt = RegExp(r'\.(?:jpg|jpeg|png|gif|webp|svg)(?:[?#]|$)');
  static final _reThumbExt = RegExp(r'\.(?:jpg|jpeg|png|webp|gif)(?:[?#]|$)');
  static final _reTeaser9s = RegExp(r'[_-](9|10|15)s[_.-]');
  static final _reHeightToken = RegExp(r'(\d{3,4})p');
  static final _reImgAlt = RegExp(
    r'<img[^>]+alt\s*=\s*"([^"]{6,120})"',
    caseSensitive: false,
  );
  static final _reSlugDash = RegExp(r'[-_]+');
  static final _reListSplitDiv = RegExp(
    r'(?=<div[^>]+class="[^"]*(?:video|thumb|item|card|post|movie|list-item)[^"]*")',
    caseSensitive: false,
  );
  static final _reListSplitHref = RegExp(r'''(?=href=["'][^"']+["'])''');
  static final _reTagOpen = RegExp(r'<a\s[^>]*>\s*$', caseSensitive: false);
  static final _reTagText = RegExp(r'>\s*([^<>]{4,120})\s*<');
  // ---- 91MD（MacCMS ym005_pc / ym005_wap）----
  // 桌面模板卡 = <li><p class="img">…（ym005_pc）；移动 UA 切 WAP 模板
  // （ym005_wap），卡 = <div class="video-item"><a href=…><div class="log">
  // <img src=…jpg alt=标题></div><div class="title">标题</div><div
  // class="video-foot"><div class="time">MM-DD</div>…。两模板统一按
  // li/video-item 边界整卡解析；两站卡上都没有时长角标，只有发布日期。
  static final _reMacCmsCard = RegExp(
    r'''(?=<(?:li[\s>]|div[^>]+class="video-item"))''',
    caseSensitive: false,
  );
  static final _reMacCmsPlayHref = RegExp(
    r'''href\s*=\s*["']([^"']*vod/play/id/\d+/sid/\d+/nid/\d+\.html)["']''',
    caseSensitive: false,
  );
  static final _reMacCmsDate = RegExp(
    r'''(?:<i[^>]*>\s*([0-9]{1,2}-[0-9]{1,2})\s*</i>|class="time"[^>]*>\s*([0-9]{1,2}-[0-9]{1,2})\s*<)''',
    caseSensitive: false,
  );
  // ---- qiAV（自研 PHP CMS）----
  static final _reQinavVideo = RegExp(r'/video/\d+\.html');
  static final _reQinavCard = RegExp(
    r'''(?=<a[^>]*href="[^"]*/video/\d+\.html")''',
    caseSensitive: false,
  );
  static final _reQinavHref = RegExp(
    r'''href\s*=\s*["']([^"']*/video/\d+\.html)["']''',
    caseSensitive: false,
  );
  // 真缩略图挂在非标准 img= 属性（src= 是 loading.gif 占位）。
  static final _reQinavImg = RegExp(
    r'''img\s*=\s*["']([^"']+\.(?:jpg|jpeg|png|webp)[^"']*)["']''',
    caseSensitive: false,
  );
  static final _reQinavTitle = RegExp(
    r'''<li\s+class="title"[^>]*>([^<]+)</li>''',
    caseSensitive: false,
  );
  static final _reQinavDur = RegExp(
    r'''class="note"[^>]*>([^<]+)</span>''',
    caseSensitive: false,
  );
  // ---- fangsung（自研 PHP + Plyr/HLS）----
  static final _reFangsungCard = RegExp(
    r'''(?=<a[^>]*href="[^"]*/a片/[^"]*")''',
  );
  static final _reFangsungHref = RegExp(
    r'''href\s*=\s*["']([^"']*/a片/[^"']*)["']''',
  );
  static final _reFangsungTitle = RegExp(
    r'''<h5\s+class="card-title"[^>]*>([^<]+)</h5>''',
    caseSensitive: false,
  );
  // fangsung 详情页 `var source = "…m3u8"`；列表卡没有时长角标，
  // 卡片时长需按需回查详情页 + HLS 播放列表（见 resolveFeedDuration）。
  static final _reFangsungSource = RegExp(
    r'''var\s+source\s*=\s*["']([^"']+\.m3u8[^"']*)["']''',
    caseSensitive: false,
  );
  static final _reExtinf = RegExp(r'#EXTINF:([\d.]+)');
  static final _reStreamInfBandwidth = RegExp(r'BANDWIDTH=(\d+)');
  // ---- 啪啪啦 papalah（自研 CMS）----
  // 播放页内联混淆块：const _HEX = [片段,...]; const _PERM = [数字,...];
  // for(i) 拼接 parts[perm.indexOf(i)] → decodeURIComponent → 去掉页内
  // .replace('TOKEN','') 的随机 token → 明文 mp4。
  static final _rePapalahVideo = RegExp(r'(^|/)v/\d+(/|$)');
  static final _rePapalahObfBlock = RegExp(
    r'''const\s+_[0-9a-f]+\s*=\s*\[([^\]]*)\];\s*const\s+_[0-9a-f]+\s*=\s*\[([0-9,\s]+)\];''',
    multiLine: true,
    dotAll: true,
  );
  static final _rePapalahStripToken = RegExp(
    r'''\.replace\('([^']+)',\s*''\)''',
  );
  // ---- _extractStreams / MacCMS ----
  static final _reHlsAbs = RegExp(
    r'''["'](https?:\\?/\\?/[^"'\s]+\.m3u8[^"'\s]*)["']''',
    caseSensitive: false,
  );
  static final _reHlsRel = RegExp(
    r'''["']([^"'\s]+\.m3u8[^"'\s]*)["']''',
    caseSensitive: false,
  );
  static final _reHlsPacked = RegExp(
    r'''(https?:\\?/\\?/[^\s"'<>]+\.m3u8[^\s"'<>]*)''',
    caseSensitive: false,
  );
  static final _reMp4Quoted = RegExp(
    r'''["'](https?:[^"']+\.mp4[^"']*)["']''',
    caseSensitive: false,
  );
  static final _reSourceSrc = RegExp(
    r'''<source[^>]+(?:src|data-src|data-lazy-src)=["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reVideoSrc = RegExp(
    r'''<video[^>]+src=["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reXvHlsSingle = RegExp(r"setVideoHLS\('([^']+)'\)");
  static final _reXvHlsDouble = RegExp(r'setVideoHLS\("([^"]+)"\)');
  static final _reXvHigh = RegExp(r"setVideoUrlHigh\('([^']+)'\)");
  static final _reXvLow = RegExp(r"setVideoUrlLow\('([^']+)'\)");
  static final _reContentUrl = RegExp(r'"contentUrl"\s*:\s*"([^"]+)"');
  static final _reContentUrlKey = RegExp(
    r'''["']contentUrl["']\s*:''',
    caseSensitive: false,
  );
  static final _reMediaKey = RegExp(
    r'''["'](?:file|videoUrl|video_url|stream|streamUrl|playUrl|hls|hlsUrl|hls_url|m3u8)["']\s*:\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reQualityMap = RegExp(
    r'''["'](\d{3,4})p?["']\s*:\s*["'](https?[^"']+)["']''',
  );
  static final _reMacCmsUrlKey = RegExp(
    r'''["']url["']\s*:\s*["']([^"']+)["']''',
  );
  static final _reMacCmsEncrypt = RegExp(r'''["']encrypt["']\s*:\s*["']?(\d+)''');
  static final _reMacCmsDirectUrl = RegExp(
    r'''["']url["']\s*:\s*["'](https?[^"']+\.(?:m3u8|mp4)[^"']*)["']''',
    caseSensitive: false,
  );
  static final _reAggKvsMarker = RegExp(
    r'kt_player|flashvars',
    caseSensitive: false,
  );
  static final _reEpornerDetailUrl = RegExp(
    r'https?://(?:www\.)?eporner\.com/(?:video-|hd-porn/)',
  );
  // ---- 时长解析链（_extractDurationLabel / _durationSecondsFromText）----
  static final _reDurationAttr = RegExp(
    r'''(?:data-|aria-)?(?:duration|length|time)\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reExplicitHms = RegExp(
    r'''(?<!\d)(\d{1,2}:\d{2}(?::\d{2})?)(?!\d)''',
  );
  static final _rePlainHms = RegExp(r'^\d{1,2}:\d{2}(?::\d{2})?$');
  static final _reDurationWord = RegExp(
    r'(?:(?<![a-z])(?:h|hr|hrs|hour|hours|min|mins|minute|minutes|sec|secs|second|seconds)\b)|(?:小时|分钟|秒|分)',
  );
  static final _reDurHms = RegExp(r'(?<!\d)(\d{1,2}):([0-5]\d):([0-5]\d)(?!\d)');
  static final _reDurMs = RegExp(r'(?<!\d)(\d{1,3}):([0-5]\d)(?!\d)');
  static final _reDurHoursMin = RegExp(
    r'(?<!\d)(\d+(?:\.\d+)?)\s*(?:h|hr|hrs|hour|hours)\b(?:\s*(\d+(?:\.\d+)?)\s*(?:m|min|mins|minute|minutes)\b)?(?!\s*(?:ago|前))',
  );
  static final _reDurMinutesOnly = RegExp(
    r'(?<!\d)(\d+(?:\.\d+)?)\s*(?:m|min|mins|minute|minutes)\b(?!\s*(?:ago|前))',
  );
  static final _reDurSecondsOnly = RegExp(
    r'(?<!\d)(\d+(?:\.\d+)?)\s*(?:s|sec|secs|second|seconds)\b(?!\s*(?:ago|前))',
  );
  // ---- 缩略图抽取（每卡最多 2 次）----
  static final _thumbCandidates = <(RegExp, bool)>[
    (
      RegExp(
        r'''(?:data-src|data-original|data-thumb|data-poster|data-lazy-src|data-image|data-sfwthumb|data-mzl|poster)\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
      false,
    ),
    (
      RegExp(
        r'''(?:data-srcset|srcset)\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
      true,
    ),
    (
      RegExp(
        r'''style\s*=\s*["'][^"']*background(?:-image)?\s*:\s*url\((?:'|")?([^"')]+)(?:'|")?\)[^"']*["']''',
        caseSensitive: false,
      ),
      false,
    ),
    (
      RegExp(
        r'''(?:src)\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
      false,
    ),
  ];
  // ---- 聚合站解链/付费落地识别 ----
  static final _rePromoSubdomain = RegExp(
    r'^https?://(?:join|mbr|member|members|signup|billing)\.',
    caseSensitive: false,
  );
  static final _reUrlHost = RegExp(r'^https?://([^/?]+)');
  static final _reHostPrefix = RegExp(r'^(?:www|m)\.');
  static final _reIxxxLParam = RegExp(r'[?&]l=([^&]+)');
  static final _reNonB64 = RegExp(r'[^A-Za-z0-9+/=]');
  static final _reHstUParam = RegExp(r'[?&]u=([^&\s<>"]+)');
  static final _reHstPlainUrl = RegExp(r'^https?://[A-Za-z0-9.:-]+');
  static final _reHstUrlCut = RegExp(r'[\s<>"{}|\\^`]+');
  static final _reNaPlaceholder = RegExp(
    r'''/(?:na|unavailable|not[-_]?found)\.mp4(?:[?#/]|$)''',
  );
  // ---- Cloudflare/拦截页标记（大小写不敏感组合扫描，免整页小写副本）----
  static final _reBlockMarkers = RegExp(
    r'just a moment|cf-browser-verification|attention required|cloudflare|服务暂不可用|正在跳转到发布页|已满18',
    caseSensitive: false,
  );
  // ---- Eporner（JSON 兜底 / 详情流 / 卡片列表）----
  static final _reEpornerJsonUrl = RegExp(
    r'"url"\s*:\s*"(https?:[^"]+eporner[^"]+)"',
    caseSensitive: false,
  );
  static final _reEpornerJsonTitle = RegExp(r'"title"\s*:\s*"([^"]+)"');
  static final _reEpornerJsonThumb = RegExp(r'"src"\s*:\s*"(https?:[^"]+)"');
  static final _reEpornerVidPath = RegExp(r'/video-([A-Za-z0-9]+)(?:[/?#]|$)');
  static final _reEpornerDataVid = RegExp(r'''data-vid=["']([A-Za-z0-9]+)/''');
  static final _reEpornerEmbedId = RegExp(r'/embed/([A-Za-z0-9]+)');
  static final _reEpornerDloadHref = RegExp(
    r'''href\s*=\s*["']((?:https?:)?//[^"']*?/dload/[^"']+?\.mp4|/dload/[^"']+?\.mp4)["']''',
    caseSensitive: false,
  );
  static final _reEpornerDloadHeight = RegExp(r'/dload/[^/]+/(\d+)/');
  static final _reEpornerHeightP = RegExp(r'-(\d+)p(?:-av1)?\.mp4');
  static final _reEpornerGvideoMp4 = RegExp(
    r'''(https?://(?:gvideo|static)[^"'<\s]+\.mp4[^"'<\s]*)''',
    caseSensitive: false,
  );
  static final _reEpornerSourceUrl = RegExp(
    r'''"(?:src|url)"\s*:\s*"(https?:[^"]+)"''',
  );
  static final _reEpornerCardHref = RegExp(
    r'''href=["'](/video-[^"']+)["']''',
    caseSensitive: false,
  );
  static final _reEpornerCardTitle = RegExp(
    r'''<p class="mbtit"><a[^>]*>([^<]+)</a>''',
    caseSensitive: false,
  );
  static final _reEpornerCardAlt = RegExp(
    r'''img\b[^>]*\balt=["']([^"']{3,200})["']''',
    caseSensitive: false,
  );
  static final _reEpornerCardThumb = RegExp(
    r'''<img\b[^>]*\b(?:data-src|src)=["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reEpornerCardDur = RegExp(
    r'''class=["']mbtim["'][^>]*>([^<]+)<''',
    caseSensitive: false,
  );
  // ---- Stripchat / 直播间状态 ----
  static final _reStripchatModelsMark = RegExp(
    r'("models"\s*:\s*[\[{])',
    caseSensitive: false,
  );
  static final _reRoomStatus = RegExp(r'"room_status"\s*:\s*"([a-zA-Z]+)"');
  static final _reHlsSourceJson = RegExp(r'"hls_source"\s*:\s*"([^"]*)"');
  // ---- 番号 / 时长 ----
  static final _reJavCode = RegExp(r'([a-zA-Z]{2,12}-?\d{2,5}[a-zA-Z]?)');
  static final _reIsoDuration = RegExp(
    r'^P(?:(\d+)D)?T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$',
    caseSensitive: false,
  );
  static final _reMetaDuration = RegExp(
    r'<meta[^>]*(?:property|name)=["'
    '](?:video:)?duration["'
    '][^>]*content=["'
    '](\\d+)["'
    ']',
    caseSensitive: false,
  );
  static final _reFlashDuration = RegExp(
    r'''["']video_duration["']\s*:\s*["']?(\d+)''',
  );
  static final _reLenSecDuration = RegExp(
    r'''["'](?:length_sec|duration_sec)["']\s*:\s*["']?(\d+)''',
    caseSensitive: false,
  );
  static final _reVidLengthMin = RegExp(
    r'''(?:class=["'][^"']*vid-length[^"']*["'][^>]*>|Duration:\s*)(\d+)\s*min''',
    caseSensitive: false,
  );
  // ---- MacCMS 播放器 blob / parse 解链 ----
  static final _reMacCmsBlobPatterns = <RegExp>[
    RegExp(
      r'player_aaaa\s*=\s*(\{[\s\S]*?\})\s*;?\s*</script>',
      caseSensitive: false,
    ),
    RegExp(r'player_aaaa\s*=\s*(\{[\s\S]*?\})\s*;', caseSensitive: false),
    RegExp(r'player_data\s*=\s*(\{[\s\S]*?\})\s*;', caseSensitive: false),
  ];
  static final _reMacCmsParse = RegExp(
    r'''["']parse["']\s*:\s*["']([^"']+)["']''',
  );
  static final _reEmbedIframe = RegExp(
    r'''<iframe[^>]+(?:src|data-src|data-lazy-src|data-embed)=["']([^"']+)["']''',
    caseSensitive: false,
  );
  // ---- RedTube ----
  static final _reRedtubeMediaBlock = RegExp(
    r'''mediaDefinitions?\s*[:=]\s*(\[[\s\S]*?\])\s*[,;}]''',
  );
  static final _reRedtubeVideoUrl = RegExp(
    r'''"videoUrl"\s*:\s*"((?:https?:)?[^"]+)"''',
    caseSensitive: false,
  );
  static final _reRedtubeOThumb = RegExp(
    r'''data-o_thumb\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  // ---- MindGeek（PORNHUB 家族 mediaDefinitions / qualityItems）----
  static final _reMindGeekMediaBlock = RegExp(
    r'''mediaDefinitions\s*[:=]\s*(\[[\s\S]*?\])\s*[,;}]''',
  );
  static final _reMindGeekVideoObj = RegExp(
    r'''\{[^{}]*?"videoUrl"\s*:\s*"((?:https?:)?[^"]+)"[^{}]*?\}''',
    caseSensitive: false,
  );
  static final _reMindGeekVideoUrlField = RegExp(
    r'''"videoUrl"\s*:\s*"((?:https?:)?[^"]+)"''',
  );
  static final _reHeightField = RegExp(r'''"height"\s*:\s*(\d+)''');
  static final _reQualityField = RegExp(r'''"quality"\s*:\s*"?(\d+)''');
  static final _reQualityItems = RegExp(
    r'''"quality_(\d+p)"\s*:\s*"((?:https?:)?[^"]+)"''',
  );
  static final _reMindGeekLooseVideoUrl = RegExp(
    r'''["']videoUrl["']\s*:\s*["']((?:https?:)?[^"']+)["']''',
    caseSensitive: false,
  );
  // ---- Spankbang（key 循环内是插值 pattern，保持现场构造）----
  static final _reSpankbangStreamData = RegExp(
    r'''stream_data\s*=\s*(\{[\s\S]*?\})\s*;''',
  );
  static final _reSpankbangQualityMap = RegExp(
    r'''["'](\d+p)["']\s*:\s*\[\s*["'](https?[^"']+)["']''',
  );
  // ---- KVS（Kernel Video Sharing）----
  static final _reKvsUrlKey = RegExp(
    r'''(?:["']contentUrl["']\s*:|video_url\s*:|event_reporting2\s*:|video_alt_url\d*\s*:)[\s]*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reKvsImageExt = RegExp(
    r'''\.(?:jpe?g|png|webp|gif)(?:[?#]|$)''',
  );
  // ---- Our55/88XQQ DES-ECB 加密流 ----
  static final _reEncryptedConfig = RegExp(
    r'''video\s*:\s*\{[\s\S]{0,800}?id\s*:\s*["']([^"']+)["'][\s\S]{0,800}?data\s*:\s*\[([^\]]+)\]''',
    caseSensitive: false,
  );
  static final _reEncryptedDecryptReq = RegExp(
    r'''decrypt_req\s*\(\s*["']([A-Za-z0-9+/=]{24,})["']\s*,\s*["']([a-f0-9]{16,})["']\s*\)''',
    caseSensitive: false,
  );
  static final _reEncryptedBlob = RegExp(
    r'''["']([A-Za-z0-9+/]{24,}={0,2})["']''',
  );
  // ---- videoInitialData / BestJav ----
  static final _reVideoInitialData = RegExp(
    r'''<script[^>]*id=["']videoInitialData["'][^>]*>(.*?)</script>''',
    caseSensitive: false,
    dotAll: true,
  );
  static final _reBestJavMedia = RegExp(
    r'''["'](https?://[^"']+\.(?:m3u8|mp4)[^"']*)["']''',
    caseSensitive: false,
  );
  static final _reBestJavMediabook = RegExp(
    r'''data-mediabook=["'](https?://[^"']+)["']''',
    caseSensitive: false,
  );
  static final _reUrlTrailingPunct = RegExp(r'[.,;)\]!?&]+$');
  // ---- 路由 tagId 形态判定 ----
  static final _reDigitsOnly = RegExp(r'^\d+$');
  static final _qinavCategory = RegExp(r'^category-(\d+)$');
  static final _reNumericTag3 = RegExp(r'^\d{3,}$');
  static final _reSlugTag = RegExp(r'^[a-z0-9-]+$');
  static final _reCjkTag12 = RegExp(r'^[\u4e00-\u9fffA-Za-z0-9]{1,12}$');
  static final _reCjkTag20 = RegExp(r'^[\u4e00-\u9fffA-Za-z0-9]{1,20}$');
  // ---- _parseList（通用列表主链）----
  static final _reListHref = RegExp(
    r'''href\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reListTitle = RegExp(
    r'''(?:title|alt)\s*=\s*["']([^"']{3,200})["']''',
    caseSensitive: false,
  );
  static final _reListImg = RegExp(
    r'''(?:data-src|data-original|data-thumb|data-poster|src)\s*=\s*["']((?:https?:)?//[^"']+\.(?:jpg|jpeg|png|webp|gif)[^"']*|[^"']+/thumb[^"']*|[^"']+/cover[^"']*)["']''',
    caseSensitive: false,
  );
  static final _reSupjavCard = RegExp(r'^/[^/]*\d[^/]*\.html$');
  // ---- meta / <title> 抽取 ----
  static final _reMetaTag = RegExp(r'<meta\b[^>]*>', caseSensitive: false);
  static final _reHtmlAttr = RegExp(
    r'''([:\w-]+)\s*=\s*["']([^"']*)["']''',
    caseSensitive: false,
  );
  static final _reTitleTag = RegExp(
    r'<title>([^<]+)</title>',
    caseSensitive: false,
  );
  static final _reTitleSep = RegExp(r'\s[-|–—]\s');
  // ---- 直播流抽取（chaturbate / stripchat）----
  static final _reChaturbateEdgeHls = RegExp(
    r'''https?:\\?/\\?/[^\s"'<>]*(?:playlist|live|amic|edge)[^\s"'<>]*\.m3u8[^\s"'<>]*''',
    caseSensitive: false,
  );
  static final _reHlsSourceField = RegExp(
    r'''hls_source["']?\s*[:=]\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  static final _reAnyEdgeHls = RegExp(
    r'''https?:\\?/\\?/[^\s"'<>]+\.m3u8[^\s"'<>]*''',
    caseSensitive: false,
  );
  static final _reStripchatPageHls = RegExp(
    r'''https?:\\?/\\?/[^\s"'<>]*\.m3u8[^\s"'<>]*''',
    caseSensitive: false,
  );
  static final _reStripchatHlsName = RegExp(
    r'/hls/([^/]+)/',
    caseSensitive: false,
  );
  static final _reStripchatRoomName = RegExp(r'^[a-zA-Z0-9_-]{3,100}$');
  static final _reStripchatStreamName = RegExp(
    r'''["'](?:streamName|stream_name|hlsStreamName)["']\s*:\s*["']([^"']+)["']''',
    caseSensitive: false,
  );

  GenericSiteApi({Dio? dio})
      : _dio = dio ??
            AppHttpClient.create(
              headers: {
                ...AppHttpHeaders.browser,
                'Accept':
                    'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
                'Accept-Language': 'en-US,en;q=0.9,zh-CN;q=0.8',
              },
              connectTimeout: const Duration(seconds: 14),
              receiveTimeout: const Duration(seconds: 22),
            );

  final Dio _dio;

  /// Requests are short-lived, but keeping their individual tokens lets the
  /// feed screen stop every mirror/API probe as soon as iOS backgrounds it.
  RequestScope _activeRequests = RequestScope();

  /// Bumped by [cancelRequests]. Multi-stage fetches capture it at entry and
  /// abort their remaining stages when it moved: tokens created after the
  /// cancel would otherwise never be cancelled.
  int _cancelEpoch = 0;

  void cancelRequests([String reason = 'cancelled']) {
    _cancelEpoch++;
    _themePages.clear();
    final previous = _activeRequests;
    _activeRequests = RequestScope();
    previous.cancel(reason);
  }

  /// Per-site mirror health (in-memory).
  final Map<String, Map<String, MirrorHealth>> _mirrorHealth = {};
  final Map<String, String> _liveStreamNames = {};

  /// Persistent cross-session mirror ranking (probe + live-traffic driven).
  final MirrorRanker _ranker = MirrorRanker.instance;

  List<MirrorHealth> mirrorHealthFor(String siteId) => List.unmodifiable(
        _mirrorHealth[siteId]?.values ?? const <MirrorHealth>[],
      );

  /// Minimal per-origin cookie store for age gates and session redirects.
  final Map<String, Map<String, String>> _cookies = {};

  Duration _requestBudget(DateTime? deadline) {
    if (deadline == null) return _requestTimeout;
    final remaining = deadline.difference(DateTime.now());
    if (remaining.inMilliseconds <= 0) {
      throw TimeoutException('站点解析超时');
    }
    return remaining < _requestTimeout ? remaining : _requestTimeout;
  }

  void _checkFangsungRegion(String url, String? html) {
    final host = Uri.tryParse(url)?.host;
    if (host != 'www.fangsung.com' && host != 'fangsung.com') return;
    if (html != null &&
        (html.contains('Error 403 • Region Restricted') ||
            html.contains('本服务仅限部分亚洲国家及地区的用户访问'))) {
      throw const _MirrorHttpException(403, 'HTTP 403 Forbidden');
    }
  }

  Future<String> _getHtml(
    String url, {
    Map<String, String>? headers,
    Duration timeout = _requestTimeout,
    CancelToken? cancelToken,
    void Function(int statusCode)? onStatus,
    bool search = false,
  }) async {
    final origin = _originOf(url);
    final cookieHeader = origin == null ? null : _cookieHeader(origin);
    final requestHeaders = <String, String>{
      ...AppHttpHeaders.forSite(origin ?? url),
      if (cookieHeader != null) 'Cookie': cookieHeader,
      if (headers != null) ...headers,
    };
    // When callers pass a deadline-derived budget (shorter than
    // [_requestTimeout]), that budget is the TOTAL for the whole pipeline.
    // Without decay, a blocked mirror burns dio timeout + native GET + native
    // render ≈ 3× the declared limit before the caller's deadline check sees
    // it. Each later step gets only what's left.
    final started = DateTime.now();
    Duration stepBudget() {
      final left = timeout - DateTime.now().difference(started);
      return left > const Duration(milliseconds: 250)
          ? left
          : const Duration(milliseconds: 250);
    }

    final requests = _activeRequests;
    final token = requests.acquire(cancelToken);
    late final Response<String> res;
    try {
      res = await _dio
          .get<String>(
            url,
            cancelToken: token,
            options: Options(
              responseType: ResponseType.plain,
              headers: requestHeaders,
              followRedirects: true,
              validateStatus: (s) => s != null && s < 500,
            ),
          )
          .timeout(timeout);
    } on TimeoutException {
      if (!token.isCancelled) token.cancel('request timeout');
      // A hanging request usually means the cached proxy went stale or the
      // connection is dead; re-detect the system proxy before the next try.
      AppHttpClient.markProxySuspect();
      await AppHttpClient.refreshSystemProxy();
      rethrow;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout) {
        AppHttpClient.markProxySuspect();
        await AppHttpClient.refreshSystemProxy();
      }
      if (!CancelToken.isCancel(error) &&
          !token.isCancelled &&
          _shouldUseNativeFallback(error)) {
        final native = await _nativeGetHtml(
          url,
          origin: origin,
          headers: requestHeaders,
          timeout: stepBudget(),
        );
        if (native != null) return native;
      }
      rethrow;
    } finally {
      requests.release(token);
    }
    // 取消发生后不再走原生回退:调用方已经放弃,原生调用又不可取消,
    // 只会白白占用 WebView 渲染槽位。
    if (token.isCancelled) {
      // 必须抛 cancel 类的 DioException 而不是普通异常：全代码库的约定是
      // CancelToken.isCancel(e) 识别取消并中止后续阶段，_failureKind 也据
      // 此豁免镜像排名。抛 PhubException 会被当成 network 失败，误伤排名。
      throw _cancelError(url);
    }
    _storeCookies(_originOf(res.realUri.toString()), res.headers);
    final status = res.statusCode ?? 0;
    _checkFangsungRegion(url, res.data);
    onStatus?.call(status);
    // Some missing searches are 404 pages full of unrelated home cards.
    // Never parse such a response as a successful list.
    if (search && status == 404 && !_isBlockedHtml(res.data ?? '')) return '';
    if (res.statusCode == 403 || res.statusCode == 404) {
      // 404 例外：若干聚合站（hot-sex-tube 等）把不存在的分类/搜索页
      // 回跳成"首页克隆卡流"仍返回 404 状态，这是服务器语义里的兜底
      // 内容页而非失败——直接把有效 HTML 交给调用方解析（解析空会走
      // 下一个 path/镜像），别再白烧一次 WebView 渲染。
      if (res.statusCode == 404 &&
          res.data != null &&
          res.data!.trim().length > 500 &&
          !_isBlockedHtml(res.data!)) {
        return res.data!;
      }
      // Browser often still works: soft-block / bot 404 / age gate.
      final native = await _nativeGetHtml(
        url,
        origin: origin,
        headers: requestHeaders,
        timeout: stepBudget(),
      );
      if (native != null && native.trim().isNotEmpty) return native;
      if (res.statusCode == 403) {
        throw PhubException('抓取请求被拦截 (403；不代表网站失效)');
      }
      throw PhubException('页面不存在 (404)');
    }
    if (status < 200 || status >= 400) {
      final native = await _nativeGetHtml(
        url,
        origin: origin,
        headers: requestHeaders,
        timeout: stepBudget(),
      );
      if (native != null && native.trim().isNotEmpty) return native;
      throw PhubException('站点返回异常状态 ($status)');
    }
    if (res.data == null || res.data!.isEmpty) {
      final native = await _nativeGetHtml(
        url,
        origin: origin,
        headers: requestHeaders,
        timeout: stepBudget(),
      );
      if (native != null && native.trim().isNotEmpty) return native;
      throw PhubException('空响应');
    }
    final body = res.data!;
    if (_isBlockedHtml(body)) {
      final native = await _nativeGetHtml(
        url,
        origin: origin,
        headers: requestHeaders,
        timeout: stepBudget(),
      );
      if (native != null &&
          native.trim().isNotEmpty &&
          !_isBlockedHtml(native)) {
        return native;
      }
    }
    return body;
  }

  bool _shouldUseNativeFallback(DioException error) {
    final message = error.toString().toLowerCase();
    return message.contains('handshake') ||
        message.contains('certificate') ||
        message.contains('connection reset') ||
        error.response?.statusCode == 403;
  }

  Future<String?> _nativeGetHtml(
    String url, {
    required String? origin,
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    // timeout 是调用方的总预算:GET 用掉的部分必须从 render 的预算里扣掉,
    // 否则被拦截页会让原生链路超用 2 倍预算。
    final started = DateTime.now();
    var remaining = timeout;
    var response = await NativeBrowserHttp.get(
      url,
      headers: headers,
      timeout: remaining,
    );
    // Soft 404/403 bodies may still be useful; challenge pages need WK render.
    final first = response;
    final needRender = first == null ||
        first.body.isEmpty ||
        first.statusCode == 403 ||
        first.statusCode >= 500 ||
        _isBlockedHtml(first.body);
    if (needRender) {
      final left = timeout - DateTime.now().difference(started);
      remaining =
          left > const Duration(milliseconds: 250) ? left : const Duration(milliseconds: 250);
      response = await NativeBrowserHttp.render(
        url,
        headers: headers,
        timeout: remaining,
      );
    }
    if (response == null || response.body.isEmpty) {
      return null;
    }
    // Soft-block pages still return 200/403/404 with challenge HTML.
    if (response.statusCode >= 500) return null;
    if (_isBlockedHtml(response.body) && response.statusCode >= 400) {
      return null;
    }
    if (origin != null && response.cookies.isNotEmpty) {
      _cookies.putIfAbsent(origin, () => <String, String>{}).addAll(
            response.cookies,
          );
    }
    return response.body;
  }

  Future<String?> _nativeRenderHtml(
    String url, {
    required String? origin,
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    final response = await NativeBrowserHttp.render(
      url,
      headers: headers,
      timeout: timeout,
    );
    if (response == null ||
        response.statusCode < 200 ||
        response.statusCode >= 400 ||
        response.body.isEmpty) {
      return null;
    }
    if (origin != null && response.cookies.isNotEmpty) {
      _cookies.putIfAbsent(origin, () => <String, String>{}).addAll(
            response.cookies,
          );
    }
    final finalOrigin = _originOf(response.finalUrl);
    if (finalOrigin != null && response.cookies.isNotEmpty) {
      _cookies.putIfAbsent(finalOrigin, () => <String, String>{}).addAll(
            response.cookies,
          );
    }
    return response.body;
  }

  String? _cookieHeader(String origin) {
    final values = _cookies[origin];
    if (values == null || values.isEmpty) return null;
    return values.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void _storeCookies(String? origin, Headers headers) {
    if (origin == null) return;
    final raw = headers.map['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final jar = _cookies.putIfAbsent(origin, () => <String, String>{});
    for (final value in raw) {
      final pair = value.split(';').first.trim();
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      final name = pair.substring(0, eq).trim();
      final cookieValue = pair.substring(eq + 1).trim();
      if (cookieValue.isEmpty) {
        jar.remove(name);
      } else {
        jar[name] = cookieValue;
      }
    }
  }

  bool _isBlockedHtml(String html) {
    final trim = html.trimLeft();
    // Short JSON responses (e.g. {"error":"..."}, API 4xx/5xx bodies) must
    // never be treated as Cloudflare/age-gate blocking pages — doing so
    // wastes a WKWebView render slot on every API-style failure.
    if (trim.startsWith('{') || trim.startsWith('[')) return false;
    if (html.length < 350) {
      final low = html.toLowerCase();
      // 短响应本身不是拦截证据：重定向桩、纯文本 API 响应等合法短页会被
      // 误判成 Cloudflare 拦截，把健康镜像永久降权并浪费原生渲染槽位。
      // 只在同时含拦截标记时才按拦截页处理。
      return low.contains('just a moment') ||
          low.contains('cf-browser-verification') ||
          low.contains('attention required') ||
          low.contains('cloudflare');
    }
    // 整页 toLowerCase 是本函数最大的成本（200–800KB 页面每次全量副本，
    // 镜像 failover 路径最多十几次）：先用一条大小写不敏感的组合正则在
    // 原文上扫描（不分配副本），一个标记都没有就立即放行。
    if (!_reBlockMarkers.hasMatch(html)) return false;
    final low = html.toLowerCase();
    if (low.contains('just a moment') && low.contains('cloudflare')) {
      return true;
    }
    if (low.contains('cf-browser-verification')) return true;
    if (low.contains('attention required') && low.contains('cloudflare')) {
      return true;
    }
    if (low.contains('服务暂不可用') || low.contains('正在跳转到发布页')) {
      return true;
    }
    // Age-gate only landing with no video cards
    if (low.contains('已满18') &&
        html.length < 8000 &&
        !low.contains('vod') &&
        !_reVideoPathSlash.hasMatch(low)) {
      return true;
    }
    return false;
  }

  /// 统一的"已取消"异常：cancel 类型的 DioException 能被
  /// [CancelToken.isCancel] 与 [_failureKind] 一致识别，中止调用方的
  /// 多阶段回退循环而不污染镜像健康统计。
  DioException _cancelError(String url) => DioException(
        requestOptions: RequestOptions(path: url),
        type: DioExceptionType.cancel,
        message: '抓取已取消',
      );

  MirrorFailureKind _failureKind(Object error) {
    final message = error.toString().toLowerCase();
    if (error is DioException && error.type == DioExceptionType.cancel) {
      return MirrorFailureKind.cancelled;
    }
    if (error is _MirrorHttpException) {
      return error.statusCode == 403
          ? MirrorFailureKind.forbidden
          : MirrorFailureKind.network;
    }
    if (error is DioException && error.response?.statusCode == 403) {
      return MirrorFailureKind.forbidden;
    }
    if (error is TimeoutException ||
        message.contains('timeout') ||
        message.contains('timed out')) {
      return MirrorFailureKind.timeout;
    }
    if (message.contains('403') || message.contains('forbidden')) {
      return MirrorFailureKind.forbidden;
    }
    if (message.contains('cloudflare') ||
        message.contains('验证') ||
        message.contains('拦截')) {
      return MirrorFailureKind.blocked;
    }
    if (message.contains('failed host lookup') ||
        message.contains('name not resolved') ||
        message.contains('nodename nor servname') ||
        message.contains('dns')) {
      return MirrorFailureKind.dns;
    }
    if (message.contains('结构不匹配') || message.contains('解析不到')) {
      return MirrorFailureKind.structureChanged;
    }
    if (message.contains('cancel') || message.contains('取消')) {
      return MirrorFailureKind.cancelled;
    }
    return MirrorFailureKind.network;
  }

  void _recordMirror(
    SiteDef site,
    String base,
    Stopwatch watch, {
    Object? error,
  }) {
    final previous = _mirrorHealth[site.id]?[base];
    final failure = error == null ? null : _failureKind(error);
    // A later record must never downgrade a stronger failure observed for the
    // same mirror (e.g. forbidden → network): keep the most telling status.
    const priority = <MirrorFailureKind, int>{
      // Same ordering as [_bestMirrorError] — lower number is stronger.
      MirrorFailureKind.forbidden: 0,
      MirrorFailureKind.blocked: 1,
      MirrorFailureKind.structureChanged: 2,
      MirrorFailureKind.dns: 3,
      MirrorFailureKind.timeout: 4,
      MirrorFailureKind.network: 5,
    };
    if (previous?.failure != null &&
        previous!.failure != MirrorFailureKind.cancelled &&
        failure != null &&
        failure != MirrorFailureKind.cancelled) {
      final prevRank = priority[previous.failure] ?? 99;
      final newRank = priority[failure] ?? 99;
      if (prevRank < newRank) return;
    }
    final status = MirrorHealth(
      url: base,
      checkedAt: DateTime.now(),
      latency: watch.elapsed,
      failure: failure,
      detail: error?.toString(),
    );
    _mirrorHealth.putIfAbsent(site.id, () => {})[base] = status;
    // Live-traffic outcomes also feed the persistent ranker: wins lift the
    // mirror's EWMA, failures grow its streak so it sinks in future order.
    // Cancellations are control flow (another mirror won the race), NOT a
    // failure — never let them poison the ranking.
    if (failure != MirrorFailureKind.cancelled) {
      _ranker.onFetchOutcome(
        site.id,
        base,
        ok: failure == null,
        ms: watch.elapsedMilliseconds,
      );
    }
  }

  List<String> _mirrorsFor(SiteDef site) {
    final mirrors = site.mirrors.isNotEmpty
        ? List<String>.from(site.mirrors)
        : <String>[site.primaryHost];
    // 用户长按卡片手动新增的域名：不在目录镜像里也要参与抓取（放最前，
    // 用户明确指定的优先）。已存在时不动，顺序交给排名。
    final manual = MirrorRanker.instance.manualBase(site.id);
    if (manual != null &&
        !mirrors.any((m) => m.replaceAll(_reSlashEnd, '') == manual)) {
      mirrors.insert(0, manual);
    }
    return mirrors;
  }

  /// Best-effort index of [baseRaw] within the site's mirror list, normalizing
  /// Trailing-slash-normalized base match against the site's mirror list.
  /// Returns null when not found.
  int? _rankMirrorIndex(SiteDef site, String baseRaw) {
    final target = baseRaw.replaceAll(_reSlashEnd, '');
    final mirrors = _mirrorsFor(site);
    for (var i = 0; i < mirrors.length; i++) {
      if (mirrors[i].replaceAll(_reSlashEnd, '') == target) return i;
    }
    return null;
  }

  String _abs(String base, String path) {
    final p = path.trim();
    if (p.isEmpty) return base;
    if (p.startsWith('http://') || p.startsWith('https://')) return p;
    if (p.startsWith('//')) return 'https:$p';
    final baseUri = Uri.tryParse(base);
    if (baseUri == null || !baseUri.hasScheme) return p;
    return baseUri.resolve(p).toString();
  }

  /// 与 [_fetchPageWithMirrors] 配对：直播 API 的 failover 走多镜像竞速，
  /// 解析时必须用实际响应的镜像 base，房间 URL 才不会指向刚失败的那个
  /// （与 mitao/xvideos 的"相对地址锚定到实际服务的镜像"同一原则）。
  Future<({String html, String base})> _fetchLiveWithMirrors(
    SiteDef site,
    String Function(String base) pathBuilder, {
    Map<String, String>? extraHeaders,
    DateTime? deadline,
  }) async {
    final page = await _fetchPageWithMirrors(
      site,
      pathBuilder,
      extraHeaders: extraHeaders,
      deadline: deadline,
    );
    return (html: page.html, base: page.base);
  }

  Future<_FetchedPage> _fetchPageWithMirrors(
    SiteDef site,
    String Function(String base) pathBuilder, {
    Map<String, String>? extraHeaders,
    bool Function(String html, String base)? accept,
    DateTime? deadline,
    bool search = false,
  }) async {
    final cancelEpoch = _cancelEpoch;
    final mirrors = _mirrorsFor(site);

    Future<_MirrorProbe> probe(int i, [CancelToken? cancelToken]) async {
      final base = mirrors[i].replaceAll(_reSlashEnd, '');
      final watch = Stopwatch()..start();
      try {
        // Must stay inside the try: a throw from pathBuilder would surface as
        // a future error and, without the race() onError, could skip the
        // remaining-- decrement and hang the race forever.
        final url = pathBuilder(base);
        final headers = <String, String>{
          // 按站点切桌面 UA（85ro/91md 移动 UA 会拿到异步/精简模板）。
          ...AppHttpHeaders.browserFor(base),
          'Referer': '$base/',
          if (extraHeaders != null) ...extraHeaders,
        };
        var html = await _getHtml(
          url,
          headers: headers,
          search: search,
          timeout: _requestBudget(deadline),
          cancelToken: cancelToken,
          onStatus: (status) {
            if (status == 403) {
              _recordMirror(
                site,
                base,
                watch,
                error: const _MirrorHttpException(403, 'HTTP 403 Forbidden'),
              );
            }
          },
        );
        _checkFangsungRegion(url, html);
        final parser = site.parserId ?? site.id;
        if ((parser == 'redtube' && html.contains('demand device-based verification')) ||
            (parser == 'eporner' && html.contains('<title>Age verification'))) {
          throw PhubException('${site.name} 返回年龄验证页，请在浏览器中查看站点要求');
        }
        final staticBlocked = _isBlockedHtml(html);
        final staticRejected = accept != null && !accept(html, base);
        // 原生渲染是最贵的操作（WebView 启动 + JS 质询自解 ≈ 5-10s）：
        // 渲染前再查一次取消 epoch，用户已切换 feed 就直接作废本次 probe。
        if (_cancelEpoch != cancelEpoch) {
          throw _cancelError(url);
        }
        if (staticBlocked || staticRejected) {
          final rendered = await _nativeRenderHtml(
            url,
            origin: _originOf(url),
            headers: headers,
            timeout: _requestBudget(deadline),
          );
          if (rendered != null) {
            _checkFangsungRegion(url, rendered);
            html = rendered;
          }
        }
        if (_isBlockedHtml(html)) {
          // Cloudflare 质询的 JS 大约 5 秒后自解：第一次渲染拿到的往往还是
          // 质询壳，但 Cookie 已落进 WebView 会话——立刻再渲染一次通常就
          // 是真页面（hot-sex-tube 用户侧"页面结构不匹配"的主场景）。
          final retry = await _nativeRenderHtml(
            url,
            origin: _originOf(url),
            headers: headers,
            timeout: _requestBudget(deadline),
          );
          if (retry != null) html = retry;
          if (_isBlockedHtml(html)) {
            throw PhubException('Cloudflare / Cookie 验证页拦截');
          }
        }
        if (accept != null && !accept(html, base)) {
          throw PhubException('${site.name} 页面结构不匹配');
        }
        _recordMirror(site, base, watch);
        return _MirrorProbe(
          index: i,
          page: _FetchedPage(html: html, url: url, base: base),
        );
      } catch (e) {
        _recordMirror(site, base, watch, error: e);
        return _MirrorProbe(index: i, error: e);
      }
    }

    final failures = <Object>[];
    // 与上方 probe 闭包用的同一份列表：_mirrorsFor(site) 是纯函数，
    // 两次构造内容恒等，直接复用省一次重复构建。
    final allMirrors = mirrors;
    // Persistent ranking, best mirror first. Every mirror stays in play —
    // ranking only decides the order, it never drops a domain. Falls back to
    // catalog order (and to the single primary host for custom sites).
    var rankedBases = _ranker.rankedMirrors(site);
    if (rankedBases.isEmpty) rankedBases = List<String>.from(allMirrors);
    // 归一化匹配（ranker 存的 base 去掉了尾斜杠，catalog 项可能带）：直接
    // indexOf 会在尾斜杠不一致时得到 -1，probe(mirrors[-1]) 直接 RangeError，
    // 该站点所有列表/搜索请求全挂。匹配不上的 ranker base 跳过。
    final matched = <int>{
      for (final base in rankedBases)
        if (_rankMirrorIndex(site, base) case final i?) i,
    };
    final ordered = <int>[
      ...matched,
      for (var i = 0; i < allMirrors.length; i++)
        if (!matched.contains(i)) i,
    ];

    // Parallel race over [idxs]: first healthy page wins, losers are
    // cancelled immediately so they stop holding sockets / render slots.
    Future<_MirrorProbe?> race(List<int> idxs) async {
      if (idxs.isEmpty) return null;
      final completer = Completer<_MirrorProbe>();
      final tokens = <int, CancelToken>{
        for (final i in idxs) i: CancelToken(),
      };
      var remaining = idxs.length;
      for (final i in idxs) {
        unawaited(probe(i, tokens[i]).then(
          (result) {
            if (result.page != null && !completer.isCompleted) {
              completer.complete(result);
              for (final entry in tokens.entries) {
                if (entry.key != result.index) {
                  entry.value.cancel('mirror settled');
                }
              }
              return;
            }
            if (result.error != null) failures.add(result.error!);
            remaining--;
            if (remaining == 0 && !completer.isCompleted) {
              completer.complete(
                _MirrorProbe(index: -1, error: _bestMirrorError(failures)),
              );
            }
          },
          // Belt-and-braces: a probe that throws outside its own try must
          // still decrement, or the race would never complete.
          onError: (Object e) {
            failures.add(e);
            remaining--;
            if (remaining == 0 && !completer.isCompleted) {
              completer.complete(
                _MirrorProbe(index: -1, error: _bestMirrorError(failures)),
              );
            }
          },
        ));
      }
      return completer.future;
    }

    if (ordered.isNotEmpty) {
      // Stage 1 — fast path: the fastest known mirror alone, so a slow or
      // geo-blocked domain can never hold the whole request hostage.
      final first = await probe(ordered.first);
      if (first.page != null) {
        return first.page!;
      }
      if (first.error != null) failures.add(first.error!);
      // 取消发生在 stage-1 期间就不再扇出 stage-2：此时 cancelRequests 已
      // 清空登记表，stage-2 新建的 token 永远不会被取消，只剩全量并发空跑。
      // stage-1 的失败里已带 cancelled 错误，_bestMirrorError 会把它排最前。
      if (_cancelEpoch == cancelEpoch) {
        // Stage 2 — every other mirror in parallel (winner cancels the rest).
        // All mirrors participate; ranking only chose which one goes first.
        final rest = ordered.sublist(1);
        if (rest.isNotEmpty) {
          final result = await race(rest);
          if (result != null && result.page != null) {
            return result.page!;
          }
          if (result != null &&
              result.error != null &&
              !failures.contains(result.error)) {
            failures.add(result.error!);
          }
        }
      }
    }

    final best = _bestMirrorError(failures);
    throw best ?? PhubException('${site.name} 的所有镜像均不可用');
  }

  Object? _bestMirrorError(List<Object> errors) {
    if (errors.isEmpty) return null;
    const priority = <MirrorFailureKind, int>{
      // Cancellation is a control-flow signal, not a mirror failure. Keep it
      // ahead of earlier HTTP failures so callers stop their fallback loops.
      MirrorFailureKind.cancelled: -1,
      MirrorFailureKind.forbidden: 0,
      MirrorFailureKind.blocked: 1,
      MirrorFailureKind.structureChanged: 2,
      MirrorFailureKind.dns: 3,
      MirrorFailureKind.timeout: 4,
      MirrorFailureKind.network: 5,
    };
    errors.sort((a, b) => (priority[_failureKind(a)] ?? 99)
        .compareTo(priority[_failureKind(b)] ?? 99));
    return errors.first;
  }

  /// Feed list for a site tag (hot/new/asian/best).
  Future<List<VideoItem>> fetchFeed(
    SiteDef site, {
    String tagId = 'hot',
    int page = 1,
    int limit = 40,
    Set<String>? exclude,
  }) async {
    final deadline = DateTime.now().add(_feedResolveTimeout);
    // 多阶段循环之间必须复查取消纪元：cancelRequests 只能取消当时已登记的
    // token，循环后半段新建的请求永远收不到取消信号，不复查就会在后台
    // 继续扇出几十个网络/渲染请求。
    final epoch = _cancelEpoch;
    final seen = <String>{...?exclude};
    final results = <VideoItem>[];
    Object? lastError;
    final safePage = page < 1 ? 1 : page;

    // Site-specific API first (more reliable than HTML scrape).
    try {
      final api = await _fetchViaApi(
        site,
        tagId: tagId,
        page: safePage,
        limit: limit,
        seen: seen,
        deadline: deadline,
      );
      results.addAll(api);
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      lastError = e;
    }

    // A live directory contains profile, help and promotional links. Never
    // turn these into playable videos when a room endpoint is empty or down.
    if (site.kind == SiteKind.live && (site.isChaturbate || site.isStripchat)) {
      if (lastError != null) throw lastError;
      return results
          .where((v) => v.duration == 'LIVE' && exclude?.contains(v.viewkey) != true)
          .take(limit)
          .toList();
    }

    final shouldTryHtml = results.isEmpty ||
        (site.kind == SiteKind.video && results.length < limit);
    var parsedAnyPage = false;
    if (shouldTryHtml) {
      final paths = _listPaths(site, tagId, safePage);
      // The accept predicate runs twice per probe (once to decide whether a
      // native render is needed, once to validate the final html) — and once
      // per mirror per path. Parsing against a throwaway set keeps it free of
      // side effects, so re-parsing the same html always yields the same
      // result. The parse cache is keyed by the html ITSELF, not the mirror
      // base: different paths (and the native-render retry) serve DIFFERENT
      // html for the same base, and keying by base reused a stale parse
      // across them (killing every fallback path after the first success).
      final parsedByHtml = <(String, String), List<VideoItem>>{};
      // [seen] snapshot before this loop: the first page's own items are new
      // relative to it (so they survive), while items re-offered by later
      // paths/sources (already consumed upstream) fall out.
      final startSeen = <String>{...seen};
      for (final pathFn in paths) {
        if (results.length >= limit) break;
        if (_cancelEpoch != epoch) throw _cancelError('');
        try {
          final fetched = await _fetchPageWithMirrors(
            site,
            pathFn,
            deadline: deadline,
            accept: (html, base) {
              final items = parsedByHtml.putIfAbsent(
                (base, html),
                () => _parseFeedResponse(
                  html,
                  base,
                  <String>{},
                  site,
                  tagId: tagId,
                ),
              );
              if (items.isEmpty) return false;
              return true;
            },
          );
          final items =
              parsedByHtml[(fetched.base, fetched.html)] ?? const <VideoItem>[];
          if (items.isNotEmpty) parsedAnyPage = true;
          final fresh = <VideoItem>[];
          for (final it in items) {
            if (startSeen.add(it.viewkey)) fresh.add(it);
          }
          results.addAll(fresh);
          // Additional paths are fallbacks, not extra pages. A short but
          // valid response must not be padded with page 1 or a different tag.
          if (const {'ro85', 'xhamster', 'md91', 'tnaflix'}.contains(site.parserId ?? site.id)) {
            break;
          }
        } catch (e) {
          if (e is DioException && CancelToken.isCancel(e)) rethrow;
          lastError = e;
          continue;
        }
      }
    }

    if (results.isEmpty) {
      if (DateTime.now().isAfter(deadline)) {
        throw PhubException('${site.name} 列表解析超时，请重试或切换网络');
      }
      if (lastError != null) throw lastError;
      // 页面结构正常、只是所有条目都被去重过滤（信息流失速）：不是故障，
      // 返回空列表让上层推进页码，而不是误报"结构已改版"。
      if (parsedAnyPage) return const [];
      throw PhubException('${site.name} 页面已返回，但解析不到视频列表（页面结构可能已改版）');
    }
    if (results.length > limit) return results.sublist(0, limit);
    return results;
  }

  // Resolve only missing card labels. Never fetch an entire gallery's
  // playlists at startup, and share simultaneous lookups for the same page.
  static const _maxFeedDurationEntries = 256;
  static const _unavailableLabel = '暂不可用';
  final _feedDurationCache = <String, (DateTime, String?)>{};
  final _feedDurationFutures = <String, Future<String?>>{};
  final _durationQueue = Queue<Completer<void>>();
  int _activeDurations = 0;

  static bool supportsFeedDuration(SiteDef site) =>
      const {'fangsung', 'qinav'}.contains(site.parserId ?? site.id);

  Future<String?> resolveFeedDuration(SiteDef site, VideoItem item) {
    if (!supportsFeedDuration(site) || item.duration != '-') {
      return Future<String?>.value(null);
    }
    final url = item.url;
    final cached = _feedDurationCache.remove(url);
    if (cached != null &&
        ((cached.$2 != null && cached.$2 != _unavailableLabel) ||
            DateTime.now().difference(cached.$1) < const Duration(minutes: 1))) {
      _feedDurationCache[url] = cached;
      return Future<String?>.value(cached.$2);
    }
    final pending = _feedDurationFutures[url];
    if (pending != null) return pending;
    final epoch = _cancelEpoch;
    final future = _loadDuration(site, item, epoch)
        .then((label) {
          if (epoch == _cancelEpoch && !RequestScope.currentCancelled) {
            _feedDurationCache[url] = (DateTime.now(), label);
            if (_feedDurationCache.length > _maxFeedDurationEntries) {
              _feedDurationCache.remove(_feedDurationCache.keys.first);
            }
          }
          return label;
        })
        .whenComplete(() {
          _feedDurationFutures.remove(url);
        });
    _feedDurationFutures[url] = future;
    return future;
  }

  Future<String?> _loadDuration(SiteDef site, VideoItem item, int epoch) async {
    if (_activeDurations >= 3) {
      final slot = Completer<void>();
      _durationQueue.addLast(slot);
      await slot.future;
    } else {
      _activeDurations++;
    }
    try {
      if (epoch != _cancelEpoch || RequestScope.currentCancelled) return null;
      if ((site.parserId ?? site.id) == 'fangsung') {
        return await _resolveFangsungDuration(item);
      }
      // Some QiAV cards lack both the note and the duration meta tag.
      // Read only a verified detail or a media manifest, never page dates.
      final detail = await getVideoDetail(site, item.url);
      if (detail.durationSec > 0) return _formatDurationLabel(detail.durationSec);
      for (final stream in detail.streams) {
        if (!stream.url.toLowerCase().contains('.m3u8')) continue;
        var missing = false;
        final seconds = await _hlsDurationSeconds(
          stream.url,
          stream.referer ?? item.url,
          onStatus: (code) => missing = code == 404 || code == 410,
        );
        if (seconds > 0) return _formatDurationLabel(seconds);
        // Only the sole manifest being explicitly gone is conclusive.
        // Timeouts, blocked responses and temporary errors get no badge.
        if (missing && detail.streams.length == 1) return _unavailableLabel;
        return null;
      }
    } catch (_) {
      // A missing optional field must never block the card or playback.
    } finally {
      if (_durationQueue.isNotEmpty) {
        _durationQueue.removeFirst().complete();
      } else {
        _activeDurations--;
      }
    }
    return null;
  }

  Future<String?> _resolveFangsungDuration(VideoItem item) async {
    try {
      final html = await _getHtml(
        item.url,
        timeout: const Duration(seconds: 8),
      );
      final source = _reFangsungSource.firstMatch(html)?.group(1);
      if (source == null) return null;
      final playUrl = _abs(item.url, source.replaceAll(r'\/', '/').trim());
      final seconds = await _hlsDurationSeconds(playUrl, item.url);
      if (seconds <= 0) return null;
      return _formatDurationLabel(seconds);
    } catch (_) {
      return null;
    }
  }

  /// Sum `#EXTINF` durations. Follows the highest-bandwidth variant once when
  /// [playUrl] is a master playlist.
  Future<int> _hlsDurationSeconds(
    String playUrl,
    String pageUrl, {
    void Function(int status)? onStatus,
  }) async {
    try {
      final headers = <String, String>{
        ...AppHttpHeaders.forMediaUrl(playUrl, pageUrl: pageUrl),
        'Accept': 'application/vnd.apple.mpegurl,application/x-mpegURL,*/*',
      };
      var body = await _getHtml(
        playUrl,
        headers: headers,
        onStatus: onStatus,
        timeout: const Duration(seconds: 8),
      );
      if (body.contains('#EXT-X-STREAM-INF')) {
        final lines = LineSplitter.split(body).toList(growable: false);
        String? variant;
        var bestBw = -1;
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trim();
          if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
          final bw =
              int.tryParse(
                _reStreamInfBandwidth.firstMatch(line)?.group(1) ?? '',
              ) ??
              0;
          if (i + 1 >= lines.length) continue;
          final candidate = lines[i + 1].trim();
          if (candidate.isEmpty || candidate.startsWith('#')) continue;
          if (bw >= bestBw) {
            bestBw = bw;
            variant = candidate;
          }
        }
        if (variant == null) return 0;
        body = await _getHtml(
          _abs(playUrl, variant),
          headers: headers,
          timeout: const Duration(seconds: 8),
        );
      }
      var total = 0.0;
      for (final match in _reExtinf.allMatches(body)) {
        total += double.tryParse(match.group(1)!) ?? 0;
      }
      return total >= 1 ? total.round() : 0;
    } catch (_) {
      return 0;
    }
  }

  List<VideoItem> _parseFeedResponse(
      String body, String base, Set<String> seen, SiteDef site,
      {String? tagId}) {
    final trim = body.trimLeft();
    if (trim.startsWith('{') || trim.startsWith('[')) {
      return [
        if (site.kind == SiteKind.live)
          ..._parseLiveJson(body, base, seen, site, tagId: tagId),
        if (site.kind == SiteKind.video)
          ..._parseGenericJsonList(body, base, seen, site),
      ];
    }
    return _categoryCards(body, base, site) ?? _parseList(body, base, seen, site);
  }

  /// Prefer official/public JSON APIs when available.
  Future<List<VideoItem>> _fetchViaApi(
    SiteDef site, {
    required String tagId,
    required int page,
    required int limit,
    required Set<String> seen,
    required DateTime deadline,
  }) async {
    switch (site.parserId ?? site.id) {
      case 'eporner':
        // 分类标签走真实 /cat/{slug}/ 页面；官方 API 没有分类参数，继续调用
        // 只会把未知 query 当成 all，导致每个分类标签都是同一批内容。
        if (tagId != 'hot' && tagId != 'new' && tagId != 'best') {
          return const [];
        }
        return _fetchEpornerApi(
          site,
          tagId: tagId,
          page: page,
          limit: limit,
          seen: seen,
          deadline: deadline,
        );
      case 'chaturbate':
        return _fetchChaturbateApi(
          site,
          tagId: tagId,
          page: page,
          limit: limit,
          seen: seen,
          deadline: deadline,
        );
      case 'stripchat':
        return _fetchStripchatApi(
          site,
          tagId: tagId,
          page: page,
          limit: limit,
          seen: seen,
          deadline: deadline,
        );
      default:
        return const [];
    }
  }

  Future<List<VideoItem>> _fetchEpornerApi(
    SiteDef site, {
    required String tagId,
    required int page,
    required int limit,
    required Set<String> seen,
    required DateTime deadline,
  }) async {
    final q = switch (tagId) {
      'asian' => 'asian',
      'new' => 'all',
      'best' => 'all',
      _ => 'all',
    };
    final order = switch (tagId) {
      'new' => 'latest',
      'best' => 'top-rated',
      'asian' => 'top-weekly',
      _ => 'top-weekly',
    };
    final out = <VideoItem>[];
    // Fastest-known mirror first (persistent ranking), remaining mirrors after.
    var ordered = _ranker.rankedMirrors(site);
    if (ordered.isEmpty) ordered = List<String>.from(_mirrorsFor(site));
    final epoch = _cancelEpoch;
    for (final baseRaw in ordered) {
      if (_cancelEpoch != epoch) throw _cancelError('');
      final b = baseRaw.replaceAll(_reSlashEnd, '');
      final watch = Stopwatch()..start();
      final url = '$b/api/v2/video/search/?query=${Uri.encodeQueryComponent(q)}'
          '&per_page=${limit.clamp(1, 60)}&page=$page&thumbsize=big'
          '&order=$order&gay=0&lq=1&format=json';
      try {
        final raw = await _getHtml(
          url,
          headers: {
            ...AppHttpHeaders.forSite(b),
            'Accept': 'application/json,text/plain,*/*',
          },
          timeout: _requestBudget(deadline),
        );
        _recordMirror(site, b, watch);
        // Prefer structured JSON (url/title/default_thumb.src).
        try {
          final decoded = jsonDecode(raw);
          final list = decoded is Map
              ? (decoded['videos'] as List? ?? const [])
              : (decoded is List ? decoded : const []);
          for (final entry in list) {
            if (entry is! Map) continue;
            final map = entry.map((k, v) => MapEntry('$k', v));
            final u = (map['url'] ?? '').toString().replaceAll(r'\/', '/');
            if (u.isEmpty || !seen.add(u)) continue;
            final title = _cleanTitle((map['title'] ?? 'Eporner').toString());
            String? thumb;
            final dt = map['default_thumb'];
            if (dt is Map && dt['src'] != null) {
              thumb = dt['src'].toString().replaceAll(r'\/', '/');
            }
            final lengthMin = (map['length_min'] ?? '-').toString();
            out.add(
              VideoItem(
                url: u,
                title: title.isEmpty ? 'Eporner' : title,
                duration: lengthMin,
                thumb: thumb,
              ),
            );
            if (out.length >= limit) break;
          }
          if (out.isNotEmpty) {
            return out;
          }
        } catch (_) {}
        final videos = _reEpornerJsonUrl.allMatches(raw);
        final titles = _reEpornerJsonTitle.allMatches(raw).toList();
        final thumbs = _reEpornerJsonThumb.allMatches(raw).toList();
        var i = 0;
        for (final m in videos) {
          final u = m.group(1)!.replaceAll(r'\/', '/');
          if (!seen.add(u)) {
            i++;
            continue;
          }
          String title = 'Eporner';
          if (i < titles.length) {
            title = _cleanTitle(titles[i].group(1)!.replaceAll(r'\/', '/'));
          }
          String? thumb;
          if (i < thumbs.length) {
            thumb = thumbs[i].group(1)!.replaceAll(r'\/', '/');
          }
          out.add(VideoItem(url: u, title: title, duration: '-', thumb: thumb));
          i++;
          if (out.length >= limit) break;
        }
        if (out.isNotEmpty) {
          return out;
        }
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        _recordMirror(site, b, watch, error: e);
        continue;
      }
    }
    return out;
  }

  // Only the fallback scans are shared. Cache completed responses briefly,
  // never a request tied to another route's cancellation token.
  final _themePages = <(SiteDef, int), (DateTime, String, String)>{};

  Future<List<VideoItem>> _fetchChaturbateApi(
    SiteDef site, {
    required String tagId,
    required int page,
    required int limit,
    required Set<String> seen,
    required DateTime deadline,
  }) async {
    final out = <VideoItem>[];
    final epoch = _cancelEpoch;
    Object? failure;
    var received = false;

    Future<void> append(String path, {int? scanOffset}) async {
      if (_cancelEpoch != epoch || RequestScope.currentCancelled) {
        throw _cancelError('');
      }
      final key = (site, scanOffset ?? -1);
      final cached = scanOffset == null ? null : _themePages[key];
      try {
        final fresh = cached != null &&
            DateTime.now().difference(cached.$1) < const Duration(seconds: 12);
        final served = fresh
            ? (html: cached.$2, base: cached.$3)
            : await _fetchLiveWithMirrors(
                site, (b) => '$b$path', deadline: deadline,
              );
        if (_cancelEpoch != epoch || RequestScope.currentCancelled) {
          throw _cancelError('');
        }
        out.addAll(
          _parseLiveJson(served.html, served.base, seen, site, tagId: tagId),
        );
        received = true;
        if (!fresh && scanOffset != null && served.html.length <= 512 * 1024) {
          _themePages.remove(key);
          while (_themePages.length >= 5) {
            _themePages.remove(_themePages.keys.first);
          }
          _themePages[key] = (DateTime.now(), served.html, served.base);
        }
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        failure = e;
      }
    }

    final offset = (page - 1) * limit;
    final path =
        '/api/ts/roomlist/room-list/?limit=${limit.clamp(20, 90)}&offset=$offset';
    final gender = switch (tagId) {
      'couples' => 'c',
      'male' => 'm',
      'trans' => 't',
      'female' || 'popular' || 'hot' => 'f',
      _ => null,
    };
    if (gender != null) {
      await append('$path&genders=$gender');
      if (out.isEmpty) {
        await append(
          '/affiliates/api/onlinerooms/?format=json&limit=$limit&offset=$offset&gender=$gender',
        );
      }
    } else {
      // "tags" is ignored. "hashtags" returns the requested category. Still
      // check its actual room fields, since some mirrors pad the response.
      if (tagId != 'new') {
        await append(
          '$path&genders=f&hashtags=${Uri.encodeQueryComponent(tagId)}',
        );
        if (out.isNotEmpty) return out;
      }
      // Freshly online rooms and synonyms do not always have an exact tag.
      // Only scan the fallback when the category endpoint cannot supply them.
      const scanPages = 5;
      const scanSize = 90;
      final baseOffset = (page - 1) * scanSize * scanPages;
      for (var i = 0; i < scanPages && out.length < limit; i++) {
        final start = baseOffset + i * scanSize;
        await append(
          '/api/ts/roomlist/room-list/?limit=$scanSize&offset=$start&genders=f',
          scanOffset: start,
        );
      }
    }
    if (!received && failure != null) throw failure!;
    return out;
  }

  Future<List<VideoItem>> _fetchStripchatApi(
    SiteDef site, {
    required String tagId,
    required int page,
    required int limit,
    required Set<String> seen,
    required DateTime deadline,
  }) async {
    final out = <VideoItem>[];
    const genderTags = {'girls', 'male', 'men', 'trans', 'couples'};
    final epoch = _cancelEpoch;
    Object? failure;
    var received = false;
    // This category's SSR page can contain navigation links and no rooms.
    // The search state carries the exact query and the complete result set.
    if (tagId == 'kiiroo') {
      final rooms = await _searchRooms(site, tagId, 1, deadline);
      return rooms.skip((page - 1) * limit).take(limit).toList();
    }
    if (!genderTags.contains(tagId)) {
      // 主题标签（含"最新"）走服务端渲染页 /girls/{tag}（页面内嵌 models
      // JSON）。2026-11-28 实证：/api/front/models 的 tag/filter 参数会被
      // 忽略，sortBy 只接受 stripRanking（newModels/newest 均 400），
      // 主题页 SSR 失败时**不能**回退 girls API，否则"亚/日/熟女"等分类
      // 内容与"女"完全重复（用户可见的串类 bug）。
      final paths = <String Function(String)>[
        (b) => '$b/girls/$tagId/${page > 1 ? '$page' : ''}',
        (b) => '$b/$tagId/${page > 1 ? '$page' : ''}',
        (b) => '$b/tags/$tagId/${page > 1 ? '$page' : ''}',
      ];
      for (final pathFn in paths) {
        if (_cancelEpoch != epoch) throw _cancelError('');
        try {
          final html = await _fetchPageWithMirrors(
            site,
            pathFn,
            deadline: deadline,
            accept: (body, base) => _stripchatModelsJson(body) != null,
          );
          final models = _stripchatModelsJson(html.html);
          if (models == null) continue;
          out.addAll(
            _parseLiveJson(models, html.base, seen, site, tagId: tagId),
          );
          received = true;
          if (out.isNotEmpty) return out;
        } catch (e) {
          if (e is DioException && CancelToken.isCancel(e)) rethrow;
          failure = e;
        }
      }
      if (!received && failure != null) throw failure;
      return out;
    }
    final offset = (page - 1) * limit;
    final primaryTag = switch (tagId) {
      'couples' => 'couples',
      'men' || 'male' => 'men',
      'trans' => 'trans',
      _ => 'girls',
    };
    final endpoints = <String Function(String)>[
      (b) =>
          '$b/api/front/models?limit=${limit.clamp(20, 80)}&offset=$offset&primaryTag=$primaryTag&sortBy=stripRanking',
      (b) =>
          '$b/api/models?limit=$limit&offset=$offset&primaryTag=$primaryTag&sortBy=stripRanking',
      (b) =>
          '$b/api/front/v2/models?limit=$limit&offset=$offset&primaryTag=$primaryTag&sortBy=stripRanking',
    ];
    for (final pathFn in endpoints) {
      if (_cancelEpoch != epoch) throw _cancelError('');
      try {
        final served = await _fetchLiveWithMirrors(
          site,
          pathFn,
          deadline: deadline,
        );
        out.addAll(
          _parseLiveJson(served.html, served.base, seen, site, tagId: tagId),
        );
        received = true;
        if (out.isNotEmpty) return out;
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        failure = e;
      }
    }
    if (!received && failure != null) throw failure;
    return out;
  }

  /// 从 Stripchat 服务端渲染页中提取内嵌的 models JSON 文本。
  /// 先定位 "models" 数组的结束，再回溯到包含它的顶层对象并取出整个对象，
  /// 避免"从数组中间开始扫描、首个模型 } 即误判为对象结束"的截断。
  String? _stripchatModelsJson(String html) {
    // 2026-11-28 实证：SSR 页的第一个 "models" 数组是空占位
    // （{"models":[],"isPending":true,"total":0}），真实房间在后面更大的
    // 数组里 —— 只取第一个会拿到空集，标签页于是全部回退到 girls API
    // （表现为"所有标签内容一样"）。逐个扫描所有 "models" 数组，取第一个
    // 真正含房间对象（带 "username"）的。
    final marks = _reStripchatModelsMark.allMatches(html);
    for (final mark in marks) {
      // 1) 从 "models:[" 处扫描到整个数组的结束 "]"（字符串感知）。
      var bracketDepth = 0;
      var inString = false;
      var escaped = false;
      var arrayEnd = -1;
      for (var i = mark.start; i < html.length; i++) {
        final ch = html[i];
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (ch == r'\') {
            escaped = true;
          } else if (ch == '"') {
            inString = false;
          }
          continue;
        }
        if (ch == '"') {
          inString = true;
        } else if (ch == '{' || ch == '[') {
          bracketDepth++;
        } else if (ch == '}' || ch == ']') {
          bracketDepth--;
          if (bracketDepth == 0) {
            arrayEnd = i + 1;
            break;
          }
        }
      }
      if (arrayEnd <= mark.start) continue;
      final arrayBody = html.substring(mark.end - 1, arrayEnd);
      // 空占位数组（[] 或无 username 的 pending 对象）不是目标，继续扫。
      if (!arrayBody.contains('"username"')) continue;
      // 2) 回溯到包含该数组的顶层对象起始 "{"
      final objStart = html.lastIndexOf('{', mark.start);
      if (objStart < 0) continue;
      // 3) 从对象起始扫描到配对的顶层 "}"
      var objDepth = 0;
      inString = false;
      escaped = false;
      var objEnd = -1;
      for (var i = objStart; i < html.length; i++) {
        final ch = html[i];
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (ch == r'\') {
            escaped = true;
          } else if (ch == '"') {
            inString = false;
          }
          continue;
        }
        if (ch == '"') {
          inString = true;
        } else if (ch == '{') {
          objDepth++;
        } else if (ch == '}') {
          objDepth--;
          if (objDepth == 0) {
            objEnd = i + 1;
            break;
          }
        }
      }
      if (objEnd <= objStart) continue;
      final candidate = html.substring(objStart, objEnd);
      try {
        final decoded = jsonDecode(candidate);
        if (decoded is Map && decoded['models'] != null) return candidate;
      } catch (_) {}
      // 兼容没有顶层花括号的片段：直接包装 "models" 这一节。
      try {
        final decoded = jsonDecode('{$candidate}');
        if (decoded is Map && decoded['models'] != null) return '{$candidate}';
      } catch (_) {}
    }
    return null;
  }

  List<VideoItem> _parseGenericJsonList(
    String raw,
    String base,
    Set<String> seen,
    SiteDef site,
  ) {
    final out = <VideoItem>[];
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return out;
    }

    String? firstString(Map<String, dynamic> map, List<String> keys) {
      for (final key in keys) {
        final value = map[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
        if (value is Map) {
          final nested = Map<String, dynamic>.from(value);
          for (final nestedKey in const ['url', 'src', 'path']) {
            final nestedValue = nested[nestedKey];
            if (nestedValue is String && nestedValue.trim().isNotEmpty) {
              return nestedValue.trim();
            }
          }
        }
      }
      return null;
    }

    void visit(dynamic node) {
      if (out.length >= 80) return;
      if (node is List) {
        for (final child in node) {
          visit(child);
          if (out.length >= 80) break;
        }
        return;
      }
      if (node is! Map) return;
      final map = Map<String, dynamic>.from(node);
      var href = firstString(map, const [
        'path',
        'url',
        'link',
        'permalink',
        'videoUrl',
        'video_url',
      ]);
      final slug = firstString(map, const ['slug']);
      href ??= slug;
      if (href != null) {
        href = href.replaceAll(r'\/', '/');
        if (slug == href && !href.contains('/') && site.id == 'av01') {
          href = '/v/$href';
        }
        final title = firstString(map, const [
          'title',
          'name',
          'videoTitle',
          'video_title',
        ]);
        if (title != null &&
            title.length >= 2 &&
            !_isJunkTitle(title) &&
            _looksLikeVideoPath(href, site)) {
          final abs = _abs(base, href);
          // 只去 fragment，保留 query：?v=N 型身份全靠 query 区分。
          final key = abs.split('#').first;
          if (seen.add(key)) {
            final thumb = firstString(map, const [
              'thumbnail',
              'thumb',
              'image',
              'poster',
              'cover',
            ]);
            final duration = firstString(map, const [
                  'duration',
                  'durationText',
                  'duration_text',
                ]) ??
                '-';
            out.add(
              VideoItem(
                url: abs,
                title: _cleanTitle(title),
                duration: duration,
                thumb: thumb == null ? null : _abs(base, thumb),
              ),
            );
          }
        }
      }
      for (final value in map.values) {
        if (value is Map || value is List) visit(value);
        if (out.length >= 80) break;
      }
    }

    visit(decoded);
    return out;
  }

  Future<List<VideoItem>> search(
    SiteDef site,
    String query, {
    int page = 1,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final deadline = DateTime.now().add(_searchResolveTimeout);
    final p = page < 1 ? 1 : page;
    if (site.kind == SiteKind.live) return _searchRooms(site, q, p, deadline);
    if ((site.parserId ?? site.id) == 'qinav') {
      return _searchQinav(site, q, p, deadline);
    }
    final epoch = _cancelEpoch;
    final paths = _searchPaths(site, Uri.encodeQueryComponent(q), p);
    Object? lastError;
    for (final pathFn in paths) {
      if (_cancelEpoch != epoch) throw _cancelError('');
      try {
        // null signals unrecognized markup; [] is a confirmed empty result.
        // A rendered retry has a new body, even when the mirror stays the same.
        final parsed = <(String, String), List<VideoItem>?>{};
        final fetched = await _fetchPageWithMirrors(
          site,
          pathFn,
          deadline: deadline,
          search: true,
          accept: (html, base) => parsed.putIfAbsent(
            (base, html),
            () => _parseSearchPage(html, base, site, q, p),
          ) != null,
        );
        final list = parsed[(fetched.base, fetched.html)]!;
        final seen = <String>{};
        return list.where((item) => seen.add(item.viewkey)).toList();
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        if (DateTime.now().isAfter(deadline)) {
          throw PhubException('搜索超时，请重试或切换网络');
        }
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return [];
  }

  List<VideoItem> _parseSearchResponse(
    String body,
    String base,
    Set<String> seen,
    SiteDef site,
  ) {
    final trim = body.trimLeft();
    if (trim.startsWith('{') || trim.startsWith('[')) {
      return _parseGenericJsonList(body, base, seen, site);
    }
    return _parseList(body, base, seen, site);
  }

  Future<VideoDetail> getVideoDetail(
    SiteDef site,
    String url, {
    int outDecodeDepth = 0,
  }) async {
    final deadline = DateTime.now().add(_detailResolveTimeout);
    if (site.isStripchat) {
      throw PhubException('Stripchat 使用房间 WebRTC 实时播放，不使用预览 HLS');
    }
    if (site.isLangmeiParser) {
      // 浪妹系解析（浪妹视频/要发发视频）：API 是加密 JSON 而非 HTML，
      // 通用 HTML 解析链路不适用，直接转交专用解析器（无状态，可临时构造）。
      return LangmeiApi().getVideoDetail(site, url);
    }
    final ptype = site.parserId ?? site.id;
    if (ptype == 'ixxx' ||
        ptype == 'fuq' ||
        ptype == 'qorno' ||
        ptype == 'hotsextube') {
      // 旧缓存/手动粘贴可能带聚合站原始混淆外链：先离线解成合作站播放页
      //（iXXX 族 = /out/?l= msgpack 帧；hot-sex-tube = /o.php?...&u= base64url）。
      final decoded =
          ptype == 'hotsextube' ? _decodeHotsextubeOutUrl(url) : _decodeIxxxOutUrl(url);
      // 递归护栏：解链后的合作站页若又携带 /out|/o.php 视作坏链直接拒播，
      // 防止构造 URL 触发无限递归（正常合作站详情页不会反向再包一层）。
      if (decoded != null &&
          _aggPromoLandpage(decoded) &&
          (decoded.contains('/out/') || decoded.contains('/o.php?'))) {
        throw PhubException('${site.name} 条目指向broken推广链，已移除');
      }
      if (decoded != null) {
        // 解链深度护栏：自指/连环 out 链（l 参数 base64 解码回原 URL）会
        // 无限递归到栈溢出；真实合作站链 ≤1 跳。超过 1 跳按既有 broken
        // 推广链拒播（getCustomDetail 等外部入口默认 depth=0，不受影响）。
        if (outDecodeDepth >= 1) {
          throw PhubException('${site.name} 条目指向broken推广链，已移除');
        }
        return getVideoDetail(site, decoded, outDecodeDepth: outDecodeDepth + 1);
      }
      // 付费站推广落地页守卫（列表阶段 _aggPromoLandpage 已滤过，这里挡
      // 旧缓存/转存条目）：直接拒播，别开 WebView 让用户看到"订阅解锁"页。
      if (_aggPromoLandpage(url)) {
        throw PhubException('${site.name} 条目指向付费站推广页，已移除');
      }
    }
    if (site.kind == SiteKind.live) {
      final fast = await _getLiveDetailFast(site, url, deadline);
      if (fast != null) return fast;
    }
    final parsed = Uri.tryParse(url);
    final suffix = parsed == null
        ? url
        : '${parsed.path}${parsed.hasQuery ? '?${parsed.query}' : ''}';
    final candidates = <({String url, String base})>[];
    final originalBase = _originOf(url);
    if (originalBase != null) {
      candidates.add((url: url, base: originalBase));
    }
    final hubFragment = switch (ptype) {
      'fuq' => 'fuq.com',
      'qorno' => 'qorno.com',
      'hotsextube' => 'hot-sex-tube.',
      _ => 'ixxx.',
    };
    // 聚合站的条目 URL 是合作播放站（xozilla/fhgte/eporner…）：把别人的
    // 路径强行拼到聚合站镜像上只会换来 404/首页，徒耗预算还可能把外站
    // 学习镜像误判成不可用。合作站 URL 只用其原生 base 请求。
    final mirrors = (ptype == 'ixxx' ||
                ptype == 'fuq' ||
                ptype == 'qorno' ||
                ptype == 'hotsextube') &&
           !(parsed?.host.contains(hubFragment) ?? false)
        ? const <String>[]
        : _mirrorsFor(site);
    // Fastest-known mirror first (persistent ranking), remaining mirrors
    // after — every mirror stays in play for failover.
    var ranked = _ranker.rankedMirrors(site);
    if (ranked.isEmpty) ranked = List<String>.from(mirrors);
    // 合作站 URL（见上）：不加镜像候选。
    if (mirrors.isEmpty) ranked = const <String>[];
    for (final baseRaw in ranked) {
      final base = baseRaw.replaceAll(_reSlashEnd, '');
      final candidateUrl = _abs(
        base,
        suffix.startsWith('/') ? suffix : '/$suffix',
      );
      if (candidates.any((e) => e.url == candidateUrl)) continue;
      candidates.add((url: candidateUrl, base: base));
    }

    Object? lastError;
    final detailEpoch = _cancelEpoch;
    for (final candidate in candidates) {
      if (_cancelEpoch != detailEpoch) throw _cancelError(candidate.url);
      final watch = Stopwatch()..start();
      try {
        final remaining = deadline.difference(DateTime.now());
        if (remaining.inMilliseconds <= 0) break;
        final pageHeaders = AppHttpHeaders.forSite(candidate.base);
        var html = await _getHtml(
          candidate.url,
          headers: pageHeaders,
          timeout: remaining < _requestTimeout ? remaining : _requestTimeout,
        );
        if (_isBlockedHtml(html)) {
          if (_cancelEpoch != detailEpoch) throw _cancelError(candidate.url);
          final renderBudget = deadline.difference(DateTime.now());
          if (renderBudget.inMilliseconds > 0) {
            final rendered = await _nativeRenderHtml(
              candidate.url,
              origin: _originOf(candidate.url),
              headers: pageHeaders,
              timeout: renderBudget,
            );
            if (rendered != null) html = rendered;
          }
          if (_isBlockedHtml(html)) {
            throw PhubException('页面被拦截或无效');
          }
        }
        final parseBudget = deadline.difference(DateTime.now());
        if (parseBudget.inMilliseconds <= 0) break;
        late VideoDetail detail;
        try {
          detail = await _parseVideoDetail(
            site,
            candidate.url,
            html,
            candidate.base,
          ).timeout(parseBudget);
        } catch (parseError) {
          if (parseError is DioException && CancelToken.isCancel(parseError)) {
            rethrow;
          }
          final renderBudget = deadline.difference(DateTime.now());
          if (renderBudget.inMilliseconds <= 0) rethrow;
          if (_cancelEpoch != detailEpoch) throw _cancelError(candidate.url);
          final rendered = await _nativeRenderHtml(
            candidate.url,
            origin: _originOf(candidate.url),
            headers: pageHeaders,
            timeout: renderBudget,
          );
          if (rendered == null || rendered == html) rethrow;
          html = rendered;
          final renderedParseBudget = deadline.difference(DateTime.now());
          if (renderedParseBudget.inMilliseconds <= 0) rethrow;
          detail = await _parseVideoDetail(
            site,
            candidate.url,
            html,
            candidate.base,
          ).timeout(renderedParseBudget);
        }
        // Live-traffic feedback: detail fetches also feed the persistent
        // ranking, so the fastest mirror keeps winning for details too.
        _recordMirror(site, candidate.base, watch);
        // Plan A: real streams first; if empty, keep page URL for in-app WebView.
        if (detail.streams.isEmpty && site.kind == SiteKind.video) {
          return VideoDetail(
            url: detail.url,
            title: detail.title,
            description: detail.description,
            durationSec: detail.durationSec,
            thumb: detail.thumb,
            streams: const [],
            browserPlaybackUrl: candidate.url,
          );
        }
        return detail;
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        // Detail failures also count against the mirror in the ranking.
        _recordMirror(site, candidate.base, watch, error: e);
        lastError = e;
      }
    }
    // Last resort: open the original page in App WebView (not system browser).
    if (site.kind == SiteKind.video && url.startsWith('http')) {
      return VideoDetail(
        url: url,
        title: site.name,
        durationSec: 0,
        streams: const [],
        browserPlaybackUrl: url,
      );
    }
    if (DateTime.now().isAfter(deadline)) {
      throw PhubException('${site.name} 播放地址解析超时');
    }
    throw lastError ?? PhubException('无法解析播放地址：${site.name}');
  }

  Future<VideoDetail?> _getLiveDetailFast(
    SiteDef site,
    String pageUrl,
    DateTime deadline,
  ) async {
    final room = _usernameFromUrl(pageUrl);
    if (room == null || room.isEmpty) return null;

    if (site.isStripchat) {
      // Its public HLS path can redirect to a 20-second CPA VOD. The feed
      // screen therefore uses the room's real WebRTC player in WKWebView and
      // must never hand this preview URL to AVPlayer.
      return null;
    }

    if (site.isChaturbate) {
      final cached = _liveStreamNames['chaturbate:${room.toLowerCase()}'];
      if (cached != null && cached.contains('.m3u8')) {
        return VideoDetail(
          url: pageUrl,
          title: room,
          durationSec: 0,
          streams: [
            StreamQuality(
              width: 1280,
              height: 720,
              url: cached,
              referer: pageUrl,
            ),
          ],
        );
      }
      try {
        final fetched = await _fetchPageWithMirrors(
          site,
          (base) => '$base/api/chatvideocontext/$room/',
          deadline: deadline,
          extraHeaders: const {
            'Accept': 'application/json,text/plain,*/*',
            'X-Requested-With': 'XMLHttpRequest',
          },
          // 2026-11-28 实证：下播房间返回 200 JSON，room_status:"offline" +
          // hls_source:"" —— accept 不能只认 .m3u8，否则下播房会走满整条
          // 重试链（WebView 渲染等）才失败，用户干等。放行 JSON 后在这里
          // 立即判定，快速跳下一条。
          accept: (body, _) =>
              body.toLowerCase().contains('.m3u8') ||
              body.contains('"room_status"'),
        );
        if (fetched.html.contains('"room_status"')) {
          final status =
              _reRoomStatus
                  .firstMatch(fetched.html)
                  ?.group(1)
                  ?.toLowerCase();
          final hls = _reHlsSourceJson
              .firstMatch(fetched.html)
              ?.group(1);
          if (status != null && status != 'public' && status != 'private') {
            // offline / away 等非公开且不可播状态：明确报因。
            throw PhubException(
              status == 'offline' ? '主播当前不在线或已下播' : '主播当前不在直播（$status）',
            );
          }
          if (hls == null || hls.trim().isEmpty) {
            throw PhubException('主播当前不在线或已下播');
          }
        }
        final streams = await _extractLiveStreams(
          site,
          pageUrl,
          fetched.html,
          fetched.base,
        );
        if (streams.isNotEmpty) {
          return VideoDetail(
            url: pageUrl,
            title: room,
            durationSec: 0,
            streams: streams,
          );
        }
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        // 主播下播等明确原因：直接上抛让信息流快速跳下一条并 toast 提示，
        // 不走后续 HTML 解析兜底（下播房在网页里也播不了）。
        if (e is PhubException && e.message.contains('下播') ||
            e is PhubException && e.message.contains('不在线')) {
          rethrow;
        }
      }
    }
    return null;
  }

  Future<VideoDetail> _parseVideoDetail(
    SiteDef site,
    String url,
    String html,
    String base,
  ) async {
    final ptype = site.parserId ?? site.id;
    // Live rooms: try HLS from room page / API snippets
    if (site.kind == SiteKind.live) {
      if (site.isStripchat) {
        throw PhubException('Stripchat 使用房间 WebRTC 实时播放，不使用预览 HLS');
      }
      final live = await _extractLiveStreams(site, url, html, base);
      if (live.isNotEmpty) {
        return VideoDetail(
          url: url,
          title: _extractTitle(html) ?? _usernameFromUrl(url) ?? site.name,
          durationSec: 0,
          thumb: _resolvedThumb(html, url),
          streams: live,
        );
      }
      throw PhubException('无法获取直播流：${site.name}（主播可能离线）');
    }

    // 聚合站选择合作的 eporner 落地页：复用 eporner 的专用抽取（该站流由
    // 独立 AJAX 端点给出，通用宽匹配会漏）。
    if ((ptype == 'ixxx' ||
            ptype == 'fuq' ||
            ptype == 'qorno' ||
            ptype == 'hotsextube') &&
        _reEpornerDetailUrl.hasMatch(url)) {
      final ep = await _extractEpornerStreams(url, html, base);
      if (ep.isNotEmpty) {
        return VideoDetail(
          url: url,
          title: _extractTitle(html) ?? url,
          durationSec: _extractDurationSec(html),
          thumb: _resolvedThumb(html, url),
          streams: ep,
        );
      }
    }

    // Eporner: dedicated AJAX/download endpoints
    if (site.id == 'eporner') {
      final ep = await _extractEpornerStreams(url, html, base);
      if (ep.isNotEmpty) {
        return VideoDetail(
          url: url,
          title: _extractTitle(html) ?? url,
          durationSec: _extractDurationSec(html),
          thumb: _resolvedThumb(html, url),
          streams: ep,
        );
      }
    }

    // RedTube: `mediaDefinition` only holds /media/mp4 and /media/hls token
    // indexes which answer with JSON arrays of real CDN URLs. Resolve them
    // before the generic extractor hands the index itself to the player.
    if (site.id == 'redtube') {
      final rt = await _extractRedTubeStreams(url, html, base);
      if (rt.isNotEmpty) {
        return VideoDetail(
          url: url,
          title: _extractTitle(html) ?? url,
          durationSec: _extractDurationSec(html),
          thumb: _resolvedThumb(html, url),
          streams: rt,
        );
      }
    }

    // YouPorn: mediaDefinitions like Pornhub
    if (site.id == 'youporn') {
      final mg = _extractMindGeekStreams(html, pageUrl: url);
      if (mg.isNotEmpty) {
        return VideoDetail(
          url: url,
          title: _extractTitle(html) ?? url,
          durationSec: _extractDurationSec(html),
          thumb: _resolvedThumb(html, url),
          streams: mg,
        );
      }
    }

    var title = _extractTitle(html) ?? url;
    // MissAV / JAV list pages often leak wrong og:title — prefer code in URL
    if (site.id == 'missav' ||
        site.id == 'javmix' ||
        site.id == 'javgg' ||
        site.id == 'jable' ||
        site.id == '123av' ||
        site.id == '7mmtv') {
      final code = _javCodeFromUrl(url);
      if (code != null) {
        final tLow = title.toLowerCase();
        if (!tLow.contains(code.toLowerCase()) ||
            title.length < 4 ||
            _isJunkTitle(title)) {
          title = code;
        }
      }
    }

    final thumb = _resolvedThumb(html, url);
    // Resolve site-specific player formats before broad URL matching. This
    // avoids mistaking hover previews and ad assets for the full video.
    var streams = <StreamQuality>[];
    // 85ro（KVS）：flashvars 明文 video_url/video_alt_url（/get_file/ 签名
    // 直链 + v-acctoken），JS 对象键不带引号，宽匹配的 "video_url" 规则
    // 抓不到，直接走 KVS 专用抽取。
    if (site.id == 'ro85') {
      streams = _extractKvsStreams(html, url);
    }
    // 啪啪啦（自研 CMS）：video.js 壳 <source src="">，真实 mp4 由页内
    // 随机变量名的混淆 JS 块拼装（片段乱序 + perm.indexOf + unquote +
    // 去 token）；/embed/{id} 是空源死胡同，只有播放页有。
    if (site.id == 'papalah') {
      streams = _extractPapalahStreams(html, url);
    }
    // Our55 / 88XQQ: DES-encrypted player payload (video.id + data[]).
    if (site.id == 'our55' || site.id == 'xqq88') {
      streams = _extractEncryptedSiteStreams(html, url);
    }
    if (site.id == 'javmix' || site.id == 'javgg') {
      // Current JAVMix pages expose a fresh signed JSON-LD contentUrl while
      // their player video_url may already be stale. Older KVS pages need the
      // embed page, so only prefer the main page when contentUrl is present.
      final hasContentUrl = _reContentUrlKey.hasMatch(html);
      streams = hasContentUrl
          ? _extractKvsStreams(html, url)
          : await _followEmbeds(html, url, url, depth: 2);
    }
    // Note: _extractEncryptedSiteStreams / _extractKvsStreams were already
    // dispatched above for our55/xqq88 and javmix/javgg. The previous
    // "run them again on miss" pass was pure duplicate work — both
    // functions do full HTML regex scans and were being invoked twice for
    // most pages. Skip straight to the next extractor.
    if (streams.isEmpty) {
      streams = _extractVideoInitialDataStreams(html, url);
    }
    if (streams.isEmpty) {
      streams = _extractStreams(html, url);
    }
    // 聚合站合作站很多是 KVS 模板（xozilla 等：kt_player/flashvars），
    // 通用宽匹配抢不到轮次这些站的签名数据，提前用 KVS 抽取。
    if (streams.isEmpty &&
        (ptype == 'ixxx' ||
            ptype == 'fuq' ||
            ptype == 'qorno' ||
            ptype == 'hotsextube') &&
        _reAggKvsMarker.hasMatch(html)) {
      streams = _extractKvsStreams(html, url);
    }

    // MissAV / Jable often put m3u8 in packed JS or data-src
    if (streams.isEmpty) {
      streams = _extractStreamsLoose(html, url);
    }
    if (streams.isEmpty) {
      streams = await _resolveMacCmsPlayer(html, url, url);
    }
    // Follow embed iframe (up to 2 levels)
    if (streams.isEmpty) {
      streams = await _followEmbeds(html, url, url, depth: 2);
    }
    // SpankBang stream_url / stream_data
    if (streams.isEmpty && site.id == 'spankbang') {
      streams = _extractSpankbang(html, base);
    }
    // BestJAVPorn data-mediabook / encrypted player (best-effort)
    if (streams.isEmpty && (site.id == 'bestjavporn' || site.id == 'pornbest')) {
      streams = _extractBestJav(html, base);
    }

    streams = _filterPreviewStreams(streams);
    if (streams.isEmpty) {
      // Do not throw: caller attaches browserPlaybackUrl for in-app WebView.
      return VideoDetail(
        url: url,
        title: title,
        durationSec: _extractDurationSec(html),
        thumb: thumb,
        streams: const [],
        browserPlaybackUrl: url,
      );
    }
    streams.sort((a, b) {
      final ah = a.url.toLowerCase().contains('.m3u8') ? 1 : 0;
      final bh = b.url.toLowerCase().contains('.m3u8') ? 1 : 0;
      if (ah != bh) return bh.compareTo(ah);
      return b.pixels.compareTo(a.pixels);
    });
    // fangsung 详情页没有时长字段，播放列表本身带 #EXTINF；取一次媒体
    // 清单即可得到真实总时长（列表卡另走 resolveFeedDuration 按需回查）。
    var durationSec = _extractDurationSec(html);
    if (durationSec <= 0 && ptype == 'fangsung') {
      for (final stream in streams) {
        if (!stream.url.toLowerCase().contains('.m3u8')) continue;
        durationSec = await _hlsDurationSeconds(stream.url, url);
        break;
      }
    }
    return VideoDetail(
      url: url,
      title: title,
      durationSec: durationSec,
      thumb: thumb,
      streams: streams,
    );
  }

  String? _usernameFromUrl(String url) {
    final parts = Uri.tryParse(url)?.pathSegments ?? const [];
    for (final p in parts.reversed) {
      if (p.isEmpty) continue;
      if (_reUsername.hasMatch(p)) return p;
    }
    return null;
  }

  String? _javCodeFromUrl(String url) {
    // 从最后一个路径段向前找：目录/语言/分组前缀（missav 的 /dm514/、/en/）
    // 同样长得像番号，从整条 URL 从前往后取会让前缀覆盖真实番号 ——
    // 番号几乎总在靠后的段里。
    final segs = Uri.tryParse(url)?.pathSegments ?? const <String>[];
    for (final seg in segs.reversed) {
      final m = _reJavCode.firstMatch(seg);
      if (m != null) return m.group(1)?.toUpperCase();
    }
    return null;
  }

  static final _playerDuration = RegExp(
    r'''(?:itemprop=["']duration["'][^>]*>|Duration:\s*)(\d{1,3}:\d{2}(?::\d{2})?)''',
    caseSensitive: false,
  );

  int _extractDurationSec(String html) {
    final iso = _metaContent(html, {'duration'});
    if (iso != null) {
      final match = _reIsoDuration.firstMatch(iso);
      if (match != null) {
        final days = int.tryParse(match.group(1) ?? '') ?? 0;
        final hours = int.tryParse(match.group(2) ?? '') ?? 0;
        final minutes = int.tryParse(match.group(3) ?? '') ?? 0;
        final seconds = int.tryParse(match.group(4) ?? '') ?? 0;
        final total = days * 86400 + hours * 3600 + minutes * 60 + seconds;
        if (total > 0) return total;
      }
    }
    final meta = _reMetaDuration.firstMatch(html);
    if (meta != null) return int.tryParse(meta.group(1)!) ?? 0;
    final flash = _reFlashDuration.firstMatch(html);
    if (flash != null) return int.tryParse(flash.group(1)!) ?? 0;
    final seconds = _reLenSecDuration.firstMatch(html);
    if (seconds != null) return int.tryParse(seconds.group(1)!) ?? 0;
    final minutes = _reVidLengthMin.firstMatch(html);
    if (minutes != null) return (int.tryParse(minutes.group(1)!) ?? 0) * 60;
    // Full pages also contain publication timestamps and unrelated videos.
    // Only trust a duration explicitly associated with the player.
    final value = _playerDuration.firstMatch(html)?.group(1);
    if (value != null) return _durationSecondsFromText(value) ?? 0;
    return 0;
  }

  String? _macCmsPlayerBlob(String html) {
    for (final re in _reMacCmsBlobPatterns) {
      final match = re.firstMatch(html);
      if (match != null) return match.group(1);
    }
    return null;
  }

  String _decodeMacCmsUrl(String value, int encrypt) {
    if (encrypt != 2) {
      var decoded = value.replaceAll(r'\/', '/');
      if (encrypt == 1) {
        try {
          decoded = utf8.decode(base64.decode(decoded));
        } catch (_) {}
      }
      try {
        decoded = Uri.decodeFull(decoded);
      } catch (_) {}
      return decoded;
    }
    // encrypt == 2 (MacCMS): sites disagree on the payload encoding — some
    // URL-escape before base64 (mitao), others base64 raw. Try both orders
    // and prefer whichever yields a real http(s) media URL.
    final raw = value.replaceAll(r'\/', '/');
    String? mediaCandidate;
    String? httpCandidate;
    void tryOrder(String Function(String s) unescape) {
      if (mediaCandidate != null) return;
      try {
        final first = utf8.decode(base64.decode(unescape(raw)));
        final decoded = Uri.decodeFull(first);
        if (_looksLikeMediaUrl(decoded)) {
          mediaCandidate ??= decoded;
        } else if (decoded.startsWith('http') && httpCandidate == null) {
          httpCandidate = decoded;
        }
      } catch (_) {}
    }

    tryOrder(Uri.decodeComponent);
    tryOrder((s) => s);
    return mediaCandidate ?? httpCandidate ?? raw;
  }

  bool _looksLikeMediaUrl(String url) {
    final low = url.toLowerCase();
    return low.contains('.m3u8') ||
        low.contains('.mp4') ||
        low.contains('.flv') ||
        low.contains('.webm');
  }

  Future<List<StreamQuality>> _resolveMacCmsPlayer(
    String html,
    String pageUrl,
    String base,
  ) async {
    final blob = _macCmsPlayerBlob(html);
    if (blob == null) return const [];
    final urlMatch = _reMacCmsUrlKey.firstMatch(blob);
    if (urlMatch == null) return const [];
    final encrypt = int.tryParse(
          _reMacCmsEncrypt.firstMatch(blob)?.group(1) ?? '',
        ) ??
        0;
    final playerUrl = _decodeMacCmsUrl(urlMatch.group(1)!, encrypt);
    if (_looksLikeMediaUrl(playerUrl)) {
      return _extractStreams('"file":"$playerUrl"', base);
    }

    final parse =
        _reMacCmsParse.firstMatch(blob)?.group(1)?.replaceAll(r'\/', '/');
    String target;
    if (parse != null && parse.isNotEmpty) {
      final resolver = _abs(base, parse);
      final encoded = Uri.encodeQueryComponent(playerUrl);
      if (resolver.contains('{url}')) {
        target = resolver.replaceAll('{url}', encoded);
      } else if (resolver.endsWith('=') || resolver.endsWith('/')) {
        target = '$resolver$encoded';
      } else {
        target = '$resolver${resolver.contains('?') ? '&' : '?'}url=$encoded';
      }
    } else {
      target = _abs(base, playerUrl);
    }

    try {
      final resolvedHtml = await _getHtml(
        target,
        headers: {
          ...AppHttpHeaders.forSite(_originOf(target) ?? base),
          'Referer': pageUrl,
        },
      );
      var streams = _extractStreams(resolvedHtml, _originOf(target) ?? base);
      if (streams.isEmpty) {
        streams = _extractStreamsLoose(resolvedHtml, _originOf(target) ?? base);
      }
      if (streams.isEmpty) {
        streams = await _followEmbeds(
          resolvedHtml,
          target,
          target,
          depth: 1,
        );
      }
      return _filterPreviewStreams(streams);
    } catch (e) {
      if (e is DioException && CancelToken.isCancel(e)) rethrow;
      return const [];
    }
  }

  Future<List<StreamQuality>> _followEmbeds(
    String html,
    String pageUrl,
    String base, {
    int depth = 1,
    Set<String>? seen,
  }) async {
    if (depth <= 0) return const [];
    final re = _reEmbedIframe;
    final visited = seen ?? <String>{};
    var tried = 0;
    for (final emb in re.allMatches(html)) {
      try {
        final embUrl = _abs(pageUrl, emb.group(1)!);
        if (embUrl.contains('google') ||
            embUrl.contains('facebook') ||
            embUrl.contains('twitter')) {
          continue;
        }
        // 同一页里指向同一 embed 的 iframe（广告/多源标记）只取一次；
        // 跨层重复不再回访，防止 A→B→A 循环拉取。
        if (!visited.add(embUrl)) continue;
        // 每层最多试 3 个 embed：列表页顶部广告 iframe 常有 5-10 个，
        // 全试只会烧白名单外的三级域请求时间。
        if (tried >= 3) break;
        tried++;
        final embHtml = await _getHtml(
          embUrl,
          headers: {
            ...AppHttpHeaders.forSite(_originOf(embUrl) ?? base),
            'Referer': pageUrl,
          },
        );
        var streams = <StreamQuality>[
          ..._extractEncryptedSiteStreams(embHtml, embUrl),
          ..._extractKvsStreams(embHtml, embUrl),
        ];
        if (streams.isEmpty) {
          streams = _extractStreams(embHtml, embUrl);
        }
        if (streams.isEmpty) {
          streams = _extractStreamsLoose(embHtml, embUrl);
        }
        if (streams.isEmpty) {
          streams = await _followEmbeds(
            embHtml,
            embUrl,
            embUrl,
            depth: depth - 1,
            seen: visited,
          );
        }
        streams = _filterPreviewStreams(streams);
        if (streams.isNotEmpty) return streams;
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
      }
    }
    return const [];
  }

  Future<List<StreamQuality>> _extractEpornerStreams(
    String pageUrl,
    String html,
    String base,
  ) async {
    final origin = _originOf(pageUrl) ?? base;
    final vid = _reEpornerVidPath
            .firstMatch(pageUrl)
            ?.group(1) ??
        _reEpornerDataVid
            .firstMatch(html)
            ?.group(1) ??
        _reEpornerEmbedId.firstMatch(pageUrl)?.group(1);

    // 2026-11 实测：`/xhr/video/{id}/?hash=` 即使带页面 Cookie + Referer 仍
    // 返回 code 3（Authorization failed），JSON-LD 的 gvideo 直链也 403。
    // 唯一稳定可播的是下载链接 `/dload/{id}/{q}/{fid}-{q}p.mp4`（需 Referer），
    // 因此优先解析它；AV1 变体在 iOS AVPlayer 上没有解码器，直接跳过。
    final out = <StreamQuality>[];
    final seen = <String>{};
    for (final m in _reEpornerDloadHref.allMatches(html)) {
      final raw = m.group(1)!;
      if (raw.toLowerCase().contains('-av1')) continue;
      final url = _siteMediaUrl(raw, origin);
      if (url == null || !seen.add(url)) continue;
      var height = int.tryParse(
            _reEpornerDloadHeight.firstMatch(url)?.group(1) ?? '',
          ) ??
          0;
      if (height <= 0) {
        height = int.tryParse(
              _reEpornerHeightP.firstMatch(url)?.group(1) ?? '',
            ) ??
            0;
      }
      if (height <= 0) height = 720;
      // 2026-11 实测：1080/1440/2160 的 /dload 对匿名会话一律 302 到
      // /login（会员下载），放进候选只会让播放器先撞一次登录页；720 及
      // 以下才是匿名可播的清晰度。
      if (height > 720) continue;
      out.add(
        StreamQuality(
          width: (height * 16 / 9).round(),
          height: height,
          url: url,
          referer: pageUrl,
        ),
      );
    }
    if (out.isNotEmpty) {
      out.sort((a, b) => b.pixels.compareTo(a.pixels));
      return _filterPreviewStreams(out);
    }

    // Fallback: direct in page (gvideo.eporner.com / static mp4)
    out.addAll(_extractStreams(html, base));
    out.addAll(_extractStreamsLoose(html, base));
    for (final m in _reEpornerGvideoMp4.allMatches(html)) {
      final u = m.group(1)!.replaceAll(r'\/', '/');
      if (!_isPreviewUrl(u)) {
        out.add(
          StreamQuality(
            width: 1280,
            height: 720,
            url: u,
            referer: pageUrl,
          ),
        );
      }
    }

    // /xhr/video/ID or download hash links
    if (vid != null && out.isEmpty) {
      // 三个端点任一给出新流即可收工（补齐的都是同一视频的同一组流，
      // 连打三个端点只多花两倍往返时间，加速 failover 链后续阶段）。
      final before = out.length;
      for (final path in [
        '/api/v2/video/id/?id=$vid&format=json',
        '/xhr/video/$vid/',
        '/download-video/$vid/',
      ]) {
        try {
          final raw = await _getHtml(
            '$base$path',
            headers: {
              ...AppHttpHeaders.forSite(base),
              'Referer': pageUrl,
              'X-Requested-With': 'XMLHttpRequest',
              'Accept': 'application/json,text/plain,*/*',
            },
          );
          out.addAll(_extractStreams(raw, base));
          out.addAll(_extractStreamsLoose(raw, base));
          // eporner sources array
          for (final m in _reEpornerSourceUrl.allMatches(raw)) {
            final u = m.group(1)!.replaceAll(r'\/', '/');
            if ((u.contains('.mp4') || u.contains('.m3u8')) &&
                !_isPreviewUrl(u)) {
              out.add(
                StreamQuality(
                  width: 1280,
                  height: 720,
                  url: u,
                  referer: pageUrl,
                ),
              );
            }
          }
          if (out.length > before) {
            break;
          }
        } catch (e) {
          if (e is DioException && CancelToken.isCancel(e)) rethrow;
        }
      }
    }
    return _filterPreviewStreams(out);
  }

  /// RedTube: `mediaDefinition` / `mediaDefinitions` carries session-token
  /// indexes (`/media/mp4?s=…`, `/media/hls?s=…`). Fetch the indexes and parse
  /// the JSON arrays they return into real CDN URLs.
  Future<List<StreamQuality>> _extractRedTubeStreams(
    String pageUrl,
    String html,
    String base,
  ) async {
    final origin = _originOf(pageUrl) ?? base;
    final block = _reRedtubeMediaBlock.firstMatch(html);
    final blob = block?.group(1) ?? html;

    final indexes = <String>[];
    final seen = <String>{};
    // `mediaDefinition` 的对象里可能还嵌着 `segmentFormats` 子对象，按完整
    // 对象匹配会因为嵌套花括号整段失配；直接扫 videoUrl 再按媒体索引路径
    // 过滤，既能兼容嵌套结构，也不会把页面 canonical videoUrl 捡进来。
    for (final m in _reRedtubeVideoUrl.allMatches(blob)) {
      final raw = m.group(1);
      final url = _siteMediaUrl(raw, origin);
      if (url == null) continue;
      final lower = url.toLowerCase();
      if (!lower.contains('/media/hls') && !lower.contains('/media/mp4')) {
        continue;
      }
      if (seen.add(url)) indexes.add(url);
    }

    // 盒子播放器对渐进式 MP4 的兼容性最好；HLS 作为第二种传输格式兜底。
    // RedTube 的 MP4 是 moov 在文件尾部（非 faststart），且部分 CDN 边缘节点
    // 会忽略 Range 直接返回 200 全文件——播放器在 8s 内读不到 moov 就会回退
    // 网页。HLS 分片不依赖 Range，所以两种格式都保留，交给候选排序把同画质
    // 的 MP4 放前面、HLS 放第二。
    indexes.sort((a, b) {
      final am = a.contains('/media/mp4') ? 0 : 1;
      final bm = b.contains('/media/mp4') ? 0 : 1;
      return am.compareTo(bm);
    });

    Future<List<StreamQuality>> load(String indexUrl) async {
      try {
        final raw = await _getHtml(
          indexUrl,
          headers: {
            ...AppHttpHeaders.forSite(base),
            'Referer': pageUrl,
            'Accept': 'application/json,text/plain,*/*',
            'X-Requested-With': 'XMLHttpRequest',
          },
        );
        return _parseRedTubeMediaIndex(raw, pageUrl);
      } catch (e) {
        if (e is DioException && CancelToken.isCancel(e)) rethrow;
        return const [];
      }
    }

    // 两个索引并行取（各自带一次签名换取），避免详情页多等一轮往返。
    final parts = await Future.wait(indexes.map(load));
    final out = <StreamQuality>[];
    for (final part in parts) {
      for (final s in part) {
        if (seen.add(s.url)) out.add(s);
      }
    }
    out.sort((a, b) {
      final byHeight = b.height.compareTo(a.height);
      if (byHeight != 0) return byHeight;
      final ah = a.url.toLowerCase().contains('m3u8') ? 1 : 0;
      final bh = b.url.toLowerCase().contains('m3u8') ? 1 : 0;
      return ah.compareTo(bh);
    });
    return _filterPreviewStreams(out);
  }

  List<StreamQuality> _parseRedTubeMediaIndex(String raw, String pageUrl) {
    final out = <StreamQuality>[];
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return out;
    }
    final list = decoded is List ? decoded : const [];
    for (final entry in list) {
      if (entry is! Map) continue;
      final map = entry.map((k, v) => MapEntry('$k', v));
      final rawUrl = (map['videoUrl'] ?? '').toString();
      if (rawUrl.isEmpty) continue;
      final url = rawUrl.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
      if (!url.startsWith('http')) continue;
      // HLS 索引里的 width/height 是播放器尺寸（720x404），真实画质在
      // `quality`；MP4 索引则只有 quality。两边统一按 quality 计算宽高。
      var height = int.tryParse((map['quality'] ?? '').toString()) ?? 0;
      if (height <= 0) {
        height = int.tryParse((map['height'] ?? '').toString()) ?? 0;
      }
      if (height <= 0) height = url.contains('m3u8') ? 720 : 480;
      out.add(
        StreamQuality(
          width: (height * 16 / 9).round(),
          height: height,
          url: url,
          referer: pageUrl,
        ),
      );
    }
    return out;
  }

  String? _siteMediaUrl(String? raw, String origin) {
    if (raw == null || raw.isEmpty) return null;
    var url = raw.replaceAll(r'\/', '/').replaceAll('&amp;', '&').trim();
    if (url.startsWith('//')) url = 'https:$url';
    if (url.startsWith('/')) url = '$origin$url';
    if (!url.startsWith('http')) return null;
    return url;
  }

  List<StreamQuality> _extractMindGeekStreams(String html, {String? pageUrl}) {
    final streams = <StreamQuality>[];
    final seen = <String>{};
    final origin = pageUrl == null ? null : _originOf(pageUrl);

    // mediaDefinitions JSON array (Pornhub / YouPorn / RedTube)
    final block = _reMindGeekMediaBlock.firstMatch(html);
    final blob = block?.group(1) ?? html;

    // Absolute or relative videoUrl (RedTube often uses /media/hls?s=...)
    for (final m in _reMindGeekVideoObj.allMatches(blob)) {
      final obj = m.group(0)!;
      var url = _reMindGeekVideoUrlField
          .firstMatch(obj)
          ?.group(1)
          ?.replaceAll(r'\/', '/');
      if (url == null || url.isEmpty) continue;
      if (url.startsWith('//')) url = 'https:$url';
      if (url.startsWith('/') && origin != null) url = '$origin$url';
      if (!url.startsWith('http')) continue;
      if (_isPreviewUrl(url)) continue;
      // Prefer full streams; HLS ordering is applied after all candidates parse.
      var height = int.tryParse(
            _reHeightField.firstMatch(obj)?.group(1) ?? '',
          ) ??
          0;
      if (height <= 0) {
        height = int.tryParse(
              _reQualityField.firstMatch(obj)?.group(1) ?? '',
            ) ??
            0;
      }
      if (height <= 0) {
        height = url.contains('m3u8') ? 720 : 480;
      }
      if (!seen.add(url)) continue;
      final width = (height * 16 / 9).round();
      streams.add(StreamQuality(width: width, height: height, url: url));
    }

    // qualityItems (YouPorn)
    for (final m in _reQualityItems.allMatches(html)) {
      var url = m.group(2)!.replaceAll(r'\/', '/');
      if (url.startsWith('//')) url = 'https:$url';
      if (url.startsWith('/') && origin != null) url = '$origin$url';
      if (!url.startsWith('http')) continue;
      if (_isPreviewUrl(url)) continue;
      if (!seen.add(url)) continue;
      final h = int.tryParse(m.group(1)!.replaceAll('p', '')) ?? 720;
      streams.add(
        StreamQuality(width: (h * 16 / 9).round(), height: h, url: url),
      );
    }

    // Loose videoUrl / media path scan for RedTube-style pages
    for (final m in _reMindGeekLooseVideoUrl.allMatches(html)) {
      var url = m.group(1)!.replaceAll(r'\/', '/');
      if (url.startsWith('//')) url = 'https:$url';
      if (url.startsWith('/') && origin != null) url = '$origin$url';
      if (!url.startsWith('http')) continue;
      if (_isPreviewUrl(url)) continue;
      if (!seen.add(url)) continue;
      final isHls = url.contains('hls') || url.contains('m3u8');
      streams.add(
        StreamQuality(
          width: isHls ? 1280 : 854,
          height: isHls ? 720 : 480,
          url: url,
          referer: pageUrl,
        ),
      );
    }

    return streams;
  }

  List<StreamQuality> _extractSpankbang(String html, String base) {
    final out = <StreamQuality>[];
    final streamData = _reSpankbangStreamData.firstMatch(html);
    final blob = streamData?.group(1) ?? html;
    for (final m in _reSpankbangQualityMap.allMatches(blob)) {
      final h = int.tryParse(m.group(1)!.replaceAll('p', '')) ?? 720;
      final u = m.group(2)!.replaceAll(r'\/', '/');
      if (!_isPreviewUrl(u)) {
        out.add(StreamQuality(width: (h * 16 / 9).round(), height: h, url: u));
      }
    }
    for (final re in _reNamedStreamUrls) {
      final m = re.firstMatch(html);
      if (m != null) {
        final u = m.group(1)!.replaceAll(r'\/', '/');
        if (!_isPreviewUrl(u)) {
          out.add(StreamQuality(width: 1280, height: 720, url: u));
        }
      }
    }
    out.addAll(_extractStreams(html, base));
    return _filterPreviewStreams(out);
  }

  static final List<RegExp> _reNamedStreamUrls = [
    RegExp(r'''['"]m3u8['"]\s*:\s*['"](https?[^"']+)['"]'''),
    RegExp(r'''['"]stream_url_240p['"]\s*:\s*['"](https?[^"']+)['"]'''),
    RegExp(r'''['"]stream_url_320p['"]\s*:\s*['"](https?[^"']+)['"]'''),
    RegExp(r'''['"]stream_url_480p['"]\s*:\s*['"](https?[^"']+)['"]'''),
    RegExp(r'''['"]stream_url_720p['"]\s*:\s*['"](https?[^"']+)['"]'''),
    RegExp(r'''['"]stream_url_1080p['"]\s*:\s*['"](https?[^"']+)['"]'''),
  ];

  /// Kernel Video Sharing player used by current JavMix/JavGG mirrors.
  List<StreamQuality> _extractKvsStreams(String html, String base) {
    final out = <StreamQuality>[];
    final seen = <String>{};
    final origin = _originOf(base);
    final cookie = origin == null ? null : _cookieHeader(origin);
    for (final match in _reKvsUrlKey.allMatches(html)) {
      var value = match.group(1)!.replaceAll(r'\/', '/').trim();
      final absoluteAt = value.indexOf('http');
      if (absoluteAt > 0 && value.startsWith('function/')) {
        value = value.substring(absoluteAt);
      }
      if (!value.startsWith('http')) value = _abs(base, value);
      final low = value.toLowerCase();
      if (!low.contains('/get_file/') &&
          !low.contains('.mp4') &&
          !low.contains('.m3u8')) {
        continue;
      }
      if (_reKvsImageExt.hasMatch(low)) {
        continue;
      }
      if (_isPreviewUrl(value) || !seen.add(value)) continue;
      out.add(
        StreamQuality(
          width: low.contains('1080p')
              ? 1920
              : low.contains('720p')
                  ? 1280
                  : 854,
          height: low.contains('1080p')
              ? 1080
              : low.contains('720p') || low.contains('m3u8')
                  ? 720
                  : 480,
          url: value,
          referer: base,
          headers: {if (cookie != null) 'Cookie': cookie},
        ),
      );
    }
    final embedded = out.where((stream) => stream.url.contains('embed=true'));
    return embedded.isNotEmpty ? embedded.toList() : out;
  }

  /// Our55/88XQQ family encrypts `label$hlsUrl` with DES-ECB-PKCS7. The key
  /// is the first eight UTF-8 bytes of the video id, matching CryptoJS DES.
  List<StreamQuality> _extractEncryptedSiteStreams(
    String html,
    String pageUrl,
  ) {
    // Prefer structured video:{ id, data:[] }; also accept decrypt_req(data, id).
    final config = _reEncryptedConfig.firstMatch(html);
    String? id = config?.group(1);
    String encodedBlob = config?.group(2) ?? '';
    if (id == null || encodedBlob.isEmpty) {
      final alt = _reEncryptedDecryptReq.firstMatch(html);
      if (alt != null) {
        encodedBlob = '"${alt.group(1)!}"';
        id = alt.group(2);
      }
    }
    if (id == null || utf8.encode(id).length < 8) return const [];

    final out = <StreamQuality>[];
    final seen = <String>{};
    final encodedValues = encodedBlob.replaceAll(r'\/', '/');
    for (final encodedMatch in _reEncryptedBlob.allMatches(encodedValues)) {
      try {
        final clear = DesEcbPkcs7.decryptBase64Utf8(
          encodedMatch.group(1)!,
          id,
        );
        // Payload is usually "清晰度$https://...m3u8" (may have multiple $ parts).
        for (final part in clear.split(r'$').map((e) => e.trim())) {
          if (!part.startsWith('http')) continue;
          final low = part.toLowerCase();
          if (!low.contains('.m3u8') && !low.contains('.mp4')) continue;
          if (_isPreviewUrl(part) || !seen.add(part)) continue;
          final origin = _originOf(pageUrl);
          final cookie = origin == null ? null : _cookieHeader(origin);
          final isHls = low.contains('.m3u8');
          out.add(
            StreamQuality(
              width: isHls ? 1280 : 854,
              height: isHls ? 720 : 480,
              url: part,
              referer: pageUrl,
              headers: {
                if (cookie != null) 'Cookie': cookie,
                // Some CDNs check Origin for these Chinese tube mirrors.
                if (origin != null) 'Origin': origin,
              },
            ),
          );
        }
      } catch (_) {}
    }
    return out;
  }

  /// Some Chinese-drama / JS-player sites embed a <script id="videoInitialData">
  /// JSON block with per-episode HLS URLs (epPlaySrcs) or a single videoSrc.
  List<StreamQuality> _extractVideoInitialDataStreams(String html, String url) {
    final m = _reVideoInitialData.firstMatch(html);
    if (m == null) return const [];
    Object? data;
    try {
      data = jsonDecode(m.group(1)!.trim());
    } catch (_) {
      return const [];
    }
    if (data is! Map<String, dynamic>) return const [];
    final candidates = <String>{};
    void absorb(Object? v) {
      if (v is String && v.trim().isNotEmpty) candidates.add(v.trim());
      if (v is List) {
        for (final e in v) {
          absorb(e);
        }
      }
      if (v is Map) {
        for (final e in v.values) {
          absorb(e);
        }
      }
    }

    absorb(data['epPlaySrcs']);
    absorb(data['videoSrc']);
    final out = <StreamQuality>[];
    // Uri.origin 对非 http(s) scheme / 空 host 会抛 StateError，用同文件的
    // 手写版（正常 http(s) 页面 URL 返回值与 origin 完全一致）。
    final base = _originOf(url) ?? '';
    final checked = <String>{};
    for (final c in candidates) {
      final resolved =
          c.startsWith('/') && base.isNotEmpty ? '$base$c' : c;
      if (!checked.add(resolved)) continue;
      final low = resolved.toLowerCase();
      if (low.contains('.m3u8') || low.contains('.mp4')) {
        out.add(
          StreamQuality(
            width: 1280,
            height: low.contains('m3u8') ? 720 : 480,
            url: resolved,
          ),
        );
      }
    }
    return out;
  }

  List<StreamQuality> _extractBestJav(String html, String base) {
    final out = <StreamQuality>[];
    // Hover previews are short — skip data-mediabook unless nothing else
    for (final m in _reBestJavMedia.allMatches(html)) {
      // 其他抽取器都会解码 \/,这里漏了解码会得到一条死流,与
      // _extractStreams 解码后的同一条 URL 去重不上、双双入库。
      final u = m.group(1)!.replaceAll(r'\/', '/');
      if (_isPreviewUrl(u)) continue;
      out.add(
        StreamQuality(
          width: 1280,
          height: u.contains('m3u8') ? 720 : 480,
          url: u,
        ),
      );
    }
    // source tags
    out.addAll(_extractStreams(html, base));
    if (out.isEmpty) {
      // last resort: mediabook previews (may be short)
      for (final m in _reBestJavMediabook.allMatches(html)) {
        out.add(StreamQuality(width: 640, height: 360, url: m.group(1)!));
      }
    }
    return _filterPreviewStreams(out);
  }

  bool _isPreviewUrl(String url) {
    final low = url.toLowerCase();
    // faphouse（fhgte 卡 301 落点）的正片路径本身含 long_trailers —— 与
    // _extractStreams 的 add() 同款豁免，否则预览过滤器把刚解禁的正片
    // 再杀一次（两道过滤必须口径一致）。
    final scan = low.replaceAll('long_trailers', 'long_segments');
    if (scan.contains('trailer')) return true;
    if (scan.contains('preview')) return true;
    if (low.contains('thumb')) return true;
    if (low.contains('sample') && !low.contains('m3u8')) return true;
    if (low.contains('mediabook')) return true;
    if (low.contains('static.eporner.com/na.mp4')) return true;
    // MindGeek 的 `/media/hls?s=` / `/media/mp4?s=` 只是「取真实地址」的
    // JSON 索引，不是媒体本体。索引请求失败时通用宽匹配会把它当播放地址
    // 捡回来，交给播放器只会得到一段 JSON。
    if (low.contains('/media/hls?') || low.contains('/media/mp4?')) {
      return true;
    }
    if (_reNaPlaceholder.hasMatch(low)) {
      return true;
    }
    if (low.contains('/preview.')) return true;
    // MindGeek 9s teaser segments often under get_media with very short tokens
    if (_reTeaser9s.hasMatch(low)) return true;
    return false;
  }

  List<StreamQuality> _filterPreviewStreams(List<StreamQuality> input) {
    final seen = <String>{};
    final full = <StreamQuality>[];
    for (final s in input) {
      if (s.url.isEmpty || !seen.add(s.url)) continue;
      if (!_isPreviewUrl(s.url)) full.add(s);
    }
    return full;
  }

  /// iXXX 卡片的 /out/?l= 资源解链：`l` 是一段 base64 帧（审核/查重标签进场
  /// 使用的 msgpack 结构），URL 是帧里的 ASCII 字段（如
  /// https://drtvid.com/v/QJrx / https://fhgte.com/videos/tyAyMU?utm_...）。
  /// 服务器独立跳转会落到首页，所以这里离线解 out 链接，指向真实播放页。
  String? _decodeIxxxOutUrl(String url) {
    final raw = url.replaceAll('&amp;', '&');
    final m = _reIxxxLParam.firstMatch(raw);
    if (m == null) return null;
    var token = m.group(1)!;
    if (token.contains('%')) {
      try {
        token = Uri.decodeComponent(token);
      } on ArgumentError {
        // 个别坏转义：保留原始 token 继续参与 base64 过滤。
      }
    }
    final b64 = token.replaceAll(_reNonB64, '');
    if (b64.length < 16) return null;
    final padded = b64 + '=' * ((4 - b64.length % 4) % 4);
    final List<int> bytes;
    try {
      bytes = base64.decode(padded);
    } on FormatException {
      return null;
    }
    final out = _firstHttpsUrl(bytes);
    return out;
  }

  /// hot-sex-tube 卡片的 /o.php?...&u=`<base64url 合作站链接>` 解链：字母表为
  /// url-safe（- → +，_ → /），`~` 充当 '=' 填充（1 个/2 个分别对应遗留
  /// 1/2 字节）。服务器跳转不可靠且 xh.partners 落地会丢 utm 解析，卡片
  /// 直接离线解成真实播放页（hog.tv / icpvid / w4nkr / porndr / fhgte …）。
  String? _decodeHotsextubeOutUrl(String url) {
    final raw = url.replaceAll('&amp;', '&');
    final m = _reHstUParam.firstMatch(raw);
    if (m == null) return null;
    var token = m.group(1)!.trim();
    if (token.length < 12) return null;
    token = token.replaceAll('~', '=').replaceAll('-', '+').replaceAll('_', '/');
    // '=' 只能出现在填充位；长度含填充尾时直接信任，否则按 4 对齐补齐。
    final stripped = token.replaceAll('=', '');
    final padded = token +
        (token.length % 4 == 0
            ? ''
            : '=' * ((4 - stripped.length % 4) % 4));
    try {
      final bytes = base64.decode(padded);
      final text = utf8.decode(bytes, allowMalformed: true).trim();
      if (!_reHstPlainUrl.hasMatch(text)) return null;
      final cut = _reHstUrlCut.firstMatch(text);
      final u = cut == null ? text : text.substring(0, cut.start);
      return u.length > 12 ? u : null;
    } on FormatException {
      return null;
    }
  }

  /// 聚合站 /out、/o.php 解链落地的"付费推广页"名单：这些域名只展示
  /// "请订阅/注册观看"的落地页（或 utm 联盟跳转），喂进播放链路只会换来
  /// "本条无法播放（请手动上下滑）"。2026-10-28 实测：iXXX /zh/popular
  /// 240 张卡里约 1/3 是 join.mature.nl/track、reflectivedesire、vixen、
  /// xh.partners 这类无法免费播放的推广/联盟页——列表解析阶段整卡丢弃，
  /// 让货架全是真实可播的合作站条目。
  static const _aggPromoHosts = <String>[
    'reflectivedesire.com',
    'vixen.com',
    'nookies.com',
    'lustery.com',
    'pornstarfreecams.com',
    '12milf.com',
    'babestare.com',
    'xh.partners',
    'jacquieetmicheltv.net',
    'mature.nl',
  ];

  bool _aggPromoLandpage(String url) {
    final u = url.toLowerCase();
    // 付费站联盟网关/计费参数：任何一条命中即代表这是"订阅/注册解锁"的
    // 落地页，免费端永远无流：
    //  - join./mbr./members./signup./billing. 子域 —— 联盟 track 链
    //  - /track/ —— 同上（path 形态）
    //  - video-click.php —— 12milf/pornstarfreecams 等站群点击网关
    //  - nats= —— NATS 计费体系（vixen 及大量付费站联盟参数）
    //  - merchantpartnerid= —— reflectivedesire 自有域联盟参数
    //  - /lander、/tour/ —— 付费站订阅引导页路径
    if (_rePromoSubdomain.hasMatch(u) ||
        u.contains('/track/') ||
        u.contains('video-click.php') ||
        u.contains('nats=') ||
        u.contains('merchantpartnerid=') ||
        u.contains('/lander?') ||
        u.contains('/tour/')) {
      return true;
    }
    // host 精确匹配（去掉 www./m. 前缀），不做子串匹配以免 query 参数误命中。
    final m = _reUrlHost.firstMatch(u);
    if (m == null) return false;
    final host = m.group(1)!.replaceAll(_reHostPrefix, '');
    for (final h in _aggPromoHosts) {
      if (host == h || host.endsWith('.$h')) return true;
    }
    return false;
  }

  /// 在 msgpack 帧里结构化找第一个含 https 的字符串元素；找不到就退回
  /// ASCII 扫描（帧可能带自定义头，遍历失败时兜底）。
  String? _firstHttpsUrl(List<int> bytes) {
    final structured = _msgpackHttpsUrl(bytes);
    if (structured != null) return structured;
    const head = 'https://';
    for (var i = 0; i + head.length <= bytes.length; i++) {
      var ok = true;
      for (var j = 0; j < head.length; j++) {
        if (bytes[i + j] != head.codeUnitAt(j)) {
          ok = false;
          break;
        }
      }
      if (!ok) continue;
      final sb = StringBuffer();
      var lastWasQ = false;
      for (var k = i; k < bytes.length; k++) {
        final c = bytes[k];
        // 连续两个 ? 属于 msgpack 整数误当字符，真 URL 不会这样写。
        if (c == 0x3f && lastWasQ) break;
        lastWasQ = c == 0x3f;
        if (c <= 0x20 || c >= 0x7f || c == 0x22 || c == 0x27) break;
        sb.writeCharCode(c);
      }
      final u = sb.toString().replaceAll(_reUrlTrailingPunct, '');
      if (u.length > 12 && Uri.tryParse(u) != null) return u;
    }
    return null;
  }

  /// 生命值最小 msgpack 遍历：只关心在元素边界抽 url 所需的定长跳表。
  int? _msgpackSkip(List<int> b, int i, {int depth = 0}) {
    // 深度护栏：容器可互相嵌套，损坏/恶意帧（连续 array16 头）会让递归
    // 深度达数万 → 栈溢出。真实帧嵌套 ≤10 层，64 远超实际需求；超限返回
    // null，调用方走既有 ASCII 扫描兜底。
    if (depth > 64 || i >= b.length) return null;
    final c = b[i];
    if (c >= 0xa0 && c <= 0xbf) return i + 1 + (c & 0x1f);
    if (c == 0xd9 || c == 0xc4) {
      if (i + 1 >= b.length) return null;
      return i + 2 + b[i + 1];
    }
    if (c == 0xda || c == 0xc5) {
      if (i + 2 >= b.length) return null;
      return i + 3 + ((b[i + 1] << 8) | b[i + 2]);
    }
    if (c == 0xdb || c == 0xc6) {
      if (i + 3 >= b.length) return null;
      return i + 4 + ((b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]);
    }
    if (c >= 0x80 && c <= 0x8f) {
      // fixmap：{key, value} × n → 递归跳 2n 个子元素。
      final n = (c & 0x0f) * 2;
      i++;
      for (var k = 0; k < n; k++) {
        if (i >= b.length) return null;
        final r = _msgpackSkip(b, i, depth: depth + 1);
        if (r == null) return null;
        i = r;
      }
      return i;
    }
    if (c >= 0x90 && c <= 0x9f) {
      // fixarray：n 个子元素。
      final n = c & 0x0f;
      i++;
      for (var k = 0; k < n; k++) {
        if (i >= b.length) return null;
        final r = _msgpackSkip(b, i, depth: depth + 1);
        if (r == null) return null;
        i = r;
      }
      return i;
    }
    if (c >= 0xd4 && c <= 0xd8) {
      // fixext{1,2,4,8,16}：类型字节 + 数据。
      return i + 2 + (1 << (c - 0xd4));
    }
    // array16/32 与 map16/32：数量头之后逐个递归跳子元素。
    if (c == 0xdc || c == 0xdd || c == 0xde || c == 0xdf) {
      int count;
      if (c == 0xdc || c == 0xde) {
        if (i + 2 >= b.length) return null;
        count = (b[i + 1] << 8) | b[i + 2];
        i += 3;
      } else {
        if (i + 3 >= b.length) return null;
        count =
            (b[i + 1] << 24) | (b[i + 2] << 16) | (b[i + 3] << 8) | b[i + 4];
        i += 5;
      }
      if (c == 0xde || c == 0xdf) count *= 2;
      if (count > 4096) return null; // 帧外误判 / 防御性上限
      for (var k = 0; k < count; k++) {
        if (i >= b.length) return null;
        final r = _msgpackSkip(b, i, depth: depth + 1);
        if (r == null) return null;
        i = r;
      }
      return i;
    }
    if ((c >= 0x00 && c <= 0x1f) ||
        c >= 0xe0 ||
        c == 0xc0 ||
        c == 0xc1 ||
        c == 0xc2 ||
        c == 0xc3) {
      return i + 1;
    }
    switch (c) {
      case 0xcc:
        return i + 2;
      case 0xcd:
        return i + 3;
      case 0xce:
        return i + 5;
      case 0xcf:
        return i + 9;
      case 0xd0:
      case 0xd1:
        return i + 2;
      case 0xd2:
        return i + 5;
      case 0xd3:
      case 0xca:
      case 0xcb:
        return i + 9;
      default:
        // dc/dd/de/df/c7/c8/c9 等：未知锚点，交给 ASCII 兜底。
        return null;
    }
  }

  String? _msgpackHttpsUrl(List<int> bytes) {
    var i = 0;
    var guard = 0;
    while (i < bytes.length && guard++ < 256) {
      final c = bytes[i];
      int pos;
      int len;
      if (c >= 0xa0 && c <= 0xbf) {
        pos = i + 1;
        len = c & 0x1f;
      } else if (c == 0xd9) {
        if (i + 1 >= bytes.length) return null;
        len = bytes[i + 1];
        pos = i + 2;
      } else if (c == 0xda) {
        if (i + 2 >= bytes.length) return null;
        len = (bytes[i + 1] << 8) | bytes[i + 2];
        pos = i + 3;
      } else {
        final next = _msgpackSkip(bytes, i);
        if (next == null || next <= i || next > bytes.length) return null;
        i = next;
        continue;
      }
      if (pos + len > bytes.length) return null;
      if (len > 12) {
        final v = String.fromCharCodes(bytes.sublist(pos, pos + len));
        if (v.startsWith('https://') && Uri.tryParse(v) != null) return v;
      }
      i = pos + len;
    }
    return null;
  }

  /// Custom user URL: treat host as one-off site.
  Future<List<VideoItem>> fetchCustomHost(
    String baseUrl, {
    int limit = 40,
    Set<String>? exclude,
  }) async {
    final base = baseUrl.replaceAll(_reSlashEnd, '');
    final host = Uri.tryParse(base)?.host ?? base;
    final fake = SiteDef(
      id: 'custom_$host',
      name: host,
      kind: SiteKind.video,
      color: 0xFF607D8B,
      letter: host.isNotEmpty ? host[0].toUpperCase() : '?',
      mirrors: [base],
      tags: const [],
      ready: true,
    );
    return fetchFeed(fake, limit: limit, exclude: exclude);
  }

  Future<VideoDetail> getCustomDetail(String pageUrl) async {
    final origin = _originOf(pageUrl) ?? pageUrl;
    final host = Uri.tryParse(origin)?.host ?? 'custom';
    final fake = SiteDef(
      id: 'custom_$host',
      name: host,
      kind: SiteKind.video,
      color: 0xFF607D8B,
      letter: 'C',
      mirrors: [origin],
      tags: const [],
      ready: true,
    );
    return getVideoDetail(fake, pageUrl);
  }

  String? _originOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return null;
    // Uri.origin 对非 http(s) scheme 会抛 StateError（如 content://、
    // file:// 的内嵌页），且其内部构造较重；手工拼接无异常路径。
    final scheme = u.scheme.isEmpty ? 'https' : u.scheme;
    return '$scheme://${u.host}';
  }

  List<String Function(String base)> _listPaths(
    SiteDef site,
    String tagId,
    int page,
  ) {
    final id = site.parserId ?? site.id;
    final p = page < 1 ? 1 : page;
    // Site-specific first paths
    switch (id) {
      case 'xvideos':
        // 实证：/tags/{slug}/ 直达标签页成功，/best/{p} 精选页。
        return [
          if (tagId == 'hot' || tagId == 'new') (b) => '$b/?page=$p',
          if (tagId == 'best') (b) => '$b/best/$p',
          (b) => '$b/tags/$tagId/',
          (b) => '$b/?k=$tagId&p=$p',
        ];
      case 'pornhub':
        // 实证：/video?c={id} 分类页 200（c 映射逐个校准）。
        const cId = <String, int>{
          'asian': 1, 'amateur': 3, 'verified-amateurs': 138, 'milf': 29,
          'mature': 28, 'anal': 35, 'blowjob': 13, 'creampie': 15,
          'cumshot': 16, 'ebony': 17, 'latina': 26, 'lesbian': 27,
          'uncensored-hentai': 722, 'cartoon': 86, 'pov': 41,
          'threesome': 65, 'orgy': 2, 'gangbang': 80, 'squirt': 69,
          'feet': 93, 'fetish': 18, 'bondage': 10, 'big-ass': 4,
          'big-tits': 8, 'small-tits': 59, 'blonde': 9, 'brunette': 11,
          'red-head': 42, 'russian': 99, 'indian': 101, 'japanese': 111,
          'korean': 103, 'interracial': 25, 'massage': 78, 'casting': 90,
          'masturbation': 22, 'toys': 23, 'webcam': 61, 'vintage': 43,
          'public': 24, 'pissing': 211, 'cuckold': 242, 'party': 53,
          'role-play': 81, 'romantic': 522, 'striptease': 33, 'cosplay': 241,
          'solo-female': 492, 'fisting': 19, 'fingering': 592, 'euro': 55,
          'bukkake': 14, 'rough-sex': 67, 'compilation': 57, 'hardcore': 21,
        };
        final cid = cId[tagId];
        if (cid != null) {
          return [(b) => '$b/video?c=$cid&o=mr&page=$p'];
        }
        if (tagId == 'hot') return [(b) => '$b/video?o=ht&page=$p'];
        if (tagId == 'new') return [(b) => '$b/video?o=cm&page=$p'];
        if (tagId == 'best') return [(b) => '$b/video?o=tr&page=$p'];
        return [(b) => '$b/video?o=mr&page=$p'];
      case 'xnxx':
        // 2026-11-28 实测：/best/{p} 已 302 到当月（/best/2026-11 形态），
        // 旧数字分页失效；/hits/{p} 仍可用；/tags/{name}/ 302 到
        // /search/{name}（搜索即标签）；/?k= 302 到 /search/{k}/{p}。
        if (tagId == 'best') {
          final now = DateTime.now();
          final ym =
              '${now.year}-${now.month.toString().padLeft(2, '0')}';
          return [(b) => '$b/best/$ym/$p', (b) => '$b/hits/$p'];
        }
        return [
          if (tagId == 'new') (b) => '$b/search/new/$p',
          if (tagId == 'asian') (b) => '$b/?k=asian&p=$p',
          if (tagId == 'hot') (b) => '$b/hits/$p',
          // 其余标签按 XNXX 标签页/搜索页处理：/tags/{name}/ 或 /search/{name}/。
          (b) => '$b/tags/$tagId/${p > 1 ? '$p' : ''}',
          (b) => '$b/search/$tagId/${p > 1 ? '$p' : ''}',
        ];
      case 'xhamster':
        // The index advertises /{page}. A ?page=N query silently returns
        // the first page, and repeated fallback URLs duplicate the work.
        if (tagId == 'hot') return [(b) => p == 1 ? '$b/' : '$b/$p'];
        if (tagId == 'new') return [(b) => '$b/newest/$p'];
        if (tagId == 'best') return [(b) => '$b/best/$p'];
        return [(b) => '$b/categories/$tagId/$p'];
      case 'eporner':
        // 2026-11 实测：分类页是 /cat/{slug}/，第 2 页起 /cat/{slug}/{page}/。
        // /recent/{p}/ 会 302 回 /recent/（无分页），所以 hot/new/best 仍由
        // 官方 API 提供，这里只作为 API 失败后的 HTML 兜底。
        return [
          if (tagId == 'new') (b) => '$b/recent/',
          if (tagId == 'best')
            (b) => '$b/top-rated/${p > 1 ? '$p/' : ''}',
          if (tagId == 'hot')
            (b) => '$b/best-videos/${p > 1 ? '$p/' : ''}',
          (b) => '$b/cat/$tagId/${p > 1 ? '$p/' : ''}',
          (b) => '$b/cat/$tagId/',
        ];
      case 'jable':
        return [
          if (tagId == 'new') (b) => '$b/latest-updates/$p/',
          if (tagId == 'chinese-subtitle')
            (b) => '$b/categories/chinese-subtitle/$p/',
          if (tagId == 'uncensored')
            (b) => '$b/categories/uncensored/$p/',
          if (tagId == 'best') (b) => '$b/hot/$p/',
          if (tagId == 'hot') (b) => '$b/hot/$p/',
          if (tagId == 'sex-only') (b) => '$b/categories/sex-only/$p/',
          if (tagId == 'roleplay') (b) => '$b/categories/roleplay/$p/',
          if (tagId == 'uniform') (b) => '$b/categories/uniform/$p/',
          if (tagId == 'insult') (b) => '$b/categories/insult/$p/',
          if (tagId == 'bdsm') (b) => '$b/categories/bdsm/$p/',
          if (tagId == 'pov') (b) => '$b/categories/pov/$p/',
          if (tagId == 'groupsex') (b) => '$b/categories/groupsex/$p/',
          if (tagId == 'pantyhose') (b) => '$b/categories/pantyhose/$p/',
          if (tagId == 'lesbian') (b) => '$b/categories/lesbian/$p/',
          if (tagId == 'private-cam')
            (b) => '$b/categories/private-cam/$p/',
          (b) => '$b/categories/$tagId/$p/',
          (b) => '$b/tags/$tagId/${p > 1 ? '$p/' : ''}',
          (b) => '$b/latest-updates/$p/',
          (b) => '$b/new-release/$p/',
          (b) => '$b/',
        ];
      case 'missav':
        return [
          if (tagId == 'new') (b) => '$b/dm22/new?page=$p',
          if (tagId == 'asian') (b) => '$b/dm247/cn?page=$p',
          if (tagId == 'best') (b) => '$b/dm13/release?page=$p',
          if (tagId == 'hot') (b) => '$b/en?page=$p',
          (b) => '$b/dm22/new?page=$p',
          (b) => '$b/dm1/release?page=$p',
          (b) => '$b/en/release?page=$p',
          (b) => '$b/',
        ];
      case 'javgg':
        return [
          if (tagId == 'new' || tagId == 'hot')
            (b) => '$b/latest-updates/${p > 1 ? '$p/' : ''}',
          if (tagId == 'asian')
            (b) => '$b/categories/asian/${p > 1 ? '$p/' : ''}',
          if (tagId == 'best') (b) => '$b/most-popular/${p > 1 ? '$p/' : ''}',
          (b) => '$b/latest-updates/${p > 1 ? '$p/' : ''}',
          if (p == 1) (b) => '$b/',
          (b) => '$b/page/$p/',
        ];
      case 'javmix':
        return [
          if (tagId == 'new') (b) => '$b/latest-updates/${p > 1 ? '$p/' : ''}',
          if (tagId == 'asian')
            (b) => '$b/categories/asian/${p > 1 ? '$p/' : ''}',
          if (tagId == 'best') (b) => '$b/top-rated/${p > 1 ? '$p/' : ''}',
          if (tagId == 'hot') (b) => '$b/most-popular/${p > 1 ? '$p/' : ''}',
        ];
      case '7mmtv':
        return [
          if (tagId == 'new') (b) => '$b/zh/chinese_list/all/$p.html',
          if (tagId == 'asian') (b) => '$b/zh/censored_list/all/$p.html',
          if (tagId == 'best') (b) => '$b/zh/chinese_list/all/$p.html',
          if (tagId == 'hot') (b) => '$b/zh/uncensored_list/all/$p.html',
          (b) => '$b/zh/chinese_list/all/$p.html',
          (b) => '$b/zh/new_list/all/$p.html',
          (b) => '$b/zh/amateurjav_list/all/$p.html',
          (b) => '$b/zh?page=$p',
        ];
      case 'bestjavporn':
        return [
          if (p == 1) (b) => '$b/',
          if (tagId == 'new') (b) => '$b/new/page/$p/',
          if (tagId == 'asian') (b) => '$b/censored/page/$p/',
          if (tagId == 'best') (b) => '$b/best/page/$p/',
          if (tagId == 'hot') (b) => '$b/page/$p/',
          (b) => '$b/zh/page/$p/',
          (b) => '$b/page/$p/',
        ];
      case 'supjav':
        // CF JS 挑战站：每个候选失败都会触发一次 WebView 渲染（约
        // 5-10s），候选必须压到最少——失败一次就退 /zh/ 首页兜底。
        return [
          if (tagId == 'hot')
            (b) => '$b/zh/category/chinese-subtitles/page/$p',
          (b) => '$b/zh/',
        ];
      case '123av':
        // 2026-10-30 实证：/en/new?N、/en/hot、/en/censored、/en/uncensored、
        // /en/uncensored-leaked、/en/tags/{slug}、/en/all?sort=…
        return [
          if (tagId == 'new') (b) => '$b/en/new?page=$p',
          if (tagId == 'hot') (b) => '$b/en/hot?page=$p',
          if (tagId == 'uncensored') (b) => '$b/en/uncensored?page=$p',
          if (tagId == 'censored') (b) => '$b/en/censored?page=$p',
          if (tagId == 'uncensored-leaked')
            (b) => '$b/en/uncensored-leaked?page=$p',
          if (tagId == 'asian') (b) => '$b/en/uncensored?page=$p',
          if (tagId == 'best') (b) => '$b/en/all?sort=week',
          (b) => '$b/en/tags/$tagId?page=$p',
          (b) => '$b/en/new?page=$p',
          (b) => '$b/',
        ];
      case 'pornbest':
        // 2026-10-30 实证（SSR、pttptt Vue 家族）：列表 /?page=N、
        // 排序 ?sort=hits、分类 /c/{id}?page=N（可再叠 &sort=hits）。
        // 旧按 JAV 家族猜的 /new /censored /best/page/N 全是 404。
        return [
          if (tagId == 'hot' || tagId == 'best')
            (b) => '$b/?page=$p&sort=hits',
          if (tagId == 'new') (b) => '$b/?page=$p',
          if (tagId == 'asian') (b) => '$b/c/23?page=$p',
          if (_rePbCategory.hasMatch(tagId)) (b) => '$b/$tagId?page=$p',
          (b) => '$b/?page=$p',
        ];
      case 'md91':
        // MacCMS 厂牌分类页：tagId 即分类数字 id（md91Tags/md91DirectoryTags）；
        // 通用调用方（预热/随机页传 'hot' 等）兜底到 91视频(25)。页 1 两种
        // 形态都在（/type/id/{id}.html 与 /type/id/{id}/page/1.html），先走
        // 带 page 的（与第 2 页起同构，翻页少一次跳变）。
        final md91Id = _reDigitsOnly.hasMatch(tagId) ? tagId : '25';
        return [
          (b) => '$b/index.php/vod/type/id/$md91Id/page/$p.html',
          if (p == 1) (b) => '$b/index.php/vod/type/id/$md91Id.html',
        ];
      case 'qinav':
        final category = _qinavCategory.firstMatch(tagId)?.group(1);
        if (category != null) {
          final suffix = p > 1 ? '-$p' : '';
          return [(b) => '$b/category/$category$suffix.html'];
        }
        if (_reNumericTag3.hasMatch(tagId)) {
          return [
            (b) => p > 1 ? '$b/tags/$tagId-$p.html' : '$b/tags/$tagId.html',
          ];
        }
        // /hot.html now aliases the latest feed. Use the daily chart
        // for hot and the current year's chart for the overall ranking.
        if (tagId == 'hot' || tagId == 'rank') {
          final now = DateTime.now().toUtc().add(const Duration(hours: 8));
          final day = now.toIso8601String().substring(0, 10).replaceAll('-', '');
          final chart = tagId == 'rank' ? now.year.toString() : day;
          if (tagId == 'hot' && p == 1) return [(b) => '$b/rank/index.html'];
          final suffix = p > 1 ? '-$p' : '';
          return [(b) => '$b/rank/$chart$suffix.html'];
        }
        if (tagId == 'like') {
          return [(b) => p > 1 ? '$b/like-$p.html' : '$b/like.html'];
        }
        return [(b) => p > 1 ? '$b/new-$p.html' : '$b/new.html'];
      case 'ro85':
        // KVS 路由实证（2026-11）：/top-rated/{p}/（最贊，分页到 592 页）、
        // /latest-updates/{p}/、/most-popular/{p}/；标签页 /tags/{slug}/{p}/
        // （slug 卡同款 div.item，/tags/zi-pai/ 实测）。
        if (tagId == 'hot') return [(b) => '$b/top-rated/$p/'];
        if (tagId == 'new') return [(b) => '$b/latest-updates/$p/'];
        if (tagId == 'pop') return [(b) => '$b/most-popular/$p/'];
        if (_reSlugTag.hasMatch(tagId)) {
          return [(b) => '$b/tags/$tagId/$p/', if (p == 1) (b) => '$b/tags/$tagId/'];
        }
        return [(b) => '$b/top-rated/$p/'];
      case 'papalah':
        // 路由实证（2026-11）：/ 最新（?&page=N，2479 页）、/hot 熱門
        // （hot?&page=N）；标签页 /tag/{繁体词}?&q={同词}&page=N（tagId 即
        // 繁体中文标签名）。/top 是周榜但卡结构不同（无 .item），不用。
        final isPapalahTag = tagId != 'hot' &&
            tagId != 'new' &&
            _reCjkTag12.hasMatch(tagId);
        if (isPapalahTag) {
          final t = Uri.encodeComponent(tagId);
          return [(b) => '$b/tag/$t?&q=$t&page=$p'];
        }
        if (tagId == 'hot') return [(b) => '$b/hot?&page=$p'];
        return [(b) => p > 1 ? '$b/?&page=$p' : '$b/'];
      case 'fangsung':
        // 路由实证（2026-11）：最新 /a片/11/search/all?page=N（4 万条）、
        // 精选 /免费a片?page=N；标签 /a片/search/{词}?page=N（分类目录页
        // 即标签链，badge chips）。
        if (tagId == 'hot') {
          return [(b) => '$b/%E5%85%8D%E8%B4%B9a%E7%89%87?page=$p'];
        }
        if (tagId != 'new' &&
            _reCjkTag20.hasMatch(tagId)) {
          final t = Uri.encodeComponent(tagId);
          return [(b) => '$b/a%E7%89%87/search/$t?page=$p'];
        }
        return [(b) => '$b/a%E7%89%87/11/search/all?page=$p'];
      case 'av01':
        return [
          if (tagId == 'new')
            (b) => '$b/api/v1/videos?page=$p&limit=40&sort=new',
          if (tagId == 'asian')
            (b) => '$b/api/v1/videos?page=$p&limit=40&category=jp',
          if (tagId == 'best')
            (b) => '$b/api/v1/videos?page=$p&limit=40&sort=rating',
          if (tagId == 'hot')
            (b) => '$b/api/v1/videos?page=$p&limit=40&sort=hot',
          (b) => '$b/api/v1/videos?page=$p&limit=40',
          (b) => '$b/api/videos?page=$p&limit=40',
          (b) => '$b/jp?page=$p',
          (b) => '$b/',
        ];
      case 'redtube':
        // 2026-11 实测：真实排序页是 /newest、/mostviewed、/top
        // （/most-favorited 已 404，会把人拖进超时）；分类页是
        // /redtube/{slug}?page=N，首页只作兜底。
        return [
          if (tagId == 'new') (b) => '$b/newest?page=$p',
          if (tagId == 'best') (b) => '$b/top?page=$p',
          if (tagId == 'hot') (b) => '$b/mostviewed?page=$p',
          (b) => '$b/redtube/$tagId?page=$p',
          (b) => '$b/redtube/$tagId',
        ];
      case 'youporn':
        return [
          if (tagId == 'new') (b) => '$b/browse/time/?page=$p',
          if (tagId == 'asian') (b) => '$b/category/asian/?page=$p',
          if (tagId == 'best') (b) => '$b/browse/rating/?page=$p',
          if (tagId == 'hot') (b) => '$b/?page=$p',
          (b) => '$b/popular/?page=$p',
          (b) => '$b/',
        ];
      case 'spankbang':
        return [
          if (tagId == 'new') (b) => '$b/new_videos/$p/',
          if (tagId == 'asian') (b) => '$b/s/asian/$p/',
          if (tagId == 'best') (b) => '$b/trending_videos/$p/',
          if (tagId == 'hot') (b) => '$b/trending_videos/$p/',
          (b) => '$b/new_videos/$p/',
          (b) => '$b/',
        ];
      case 'freeporn':
        // Directory of outbound tube links — scrape those as playable entries.
        return [
          (b) => '$b/',
          if (tagId == 'new') (b) => '$b/videos?sort=new&page=$p',
          if (tagId == 'asian') (b) => '$b/search/asian?page=$p',
          if (tagId == 'best') (b) => '$b/videos?sort=rating&page=$p',
          if (tagId == 'hot') (b) => '$b/videos?sort=popular&page=$p',
          (b) => '$b/videos?page=$p',
        ];
      case 'tnaflix':
        return [
          if (tagId == 'new') (b) => '$b/new/?page=$p',
          if (tagId == 'asian') (b) => '$b/search.php?what=asian&page=$p',
          if (tagId == 'best') (b) => '$b/toprated/?page=$p',
          if (tagId == 'hot') (b) => '$b/?page=$p',
          (b) => '$b/search.php?what=$tagId&page=$p',
          (b) => '$b/categories/$tagId/?page=$p',
        ];
      case 'our55':
      case 'xqq88':
        // Hash-path CMS: /video/{md5}.html list cards; category via /type/{md5}.html
        // Stable category hashes from live homepage (Our55 / 88XQQ family).
        final typeHot = id == 'xqq88'
            ? '2d2ad6019f04f0babc490e1d7e5407b0'
            : '6ab222795552b5f2a80d08e054eb6eb2'; // 主播网红 / default hot
        final typeAsian = id == 'xqq88'
            ? '33aa1830f9e40d2da6188b4f089426e4'
            : 'e2d833626ebb2fcc1f34b4b768ba75ac'; // 中文字幕
        final typeNew = id == 'xqq88'
            ? '4038d7e28ac4296f5563e130a16570b4'
            : '05e63492cd2898bd6fa1c7cf36d5cd8a'; // 国产厂牌
        final typeBest = id == 'xqq88'
            ? '076fdd6d986ec12bb88d5128c5353fff'
            : 'efc9a244d59a9d510b84644f2fa79b88'; // 日本无码
        final typeId = switch (tagId) {
          'asian' => typeAsian,
          'new' => typeNew,
          'best' => typeBest,
          _ => typeHot,
        };
        return [
          if (p == 1) (b) => '$b/',
          (b) => '$b/type/$typeId.html${p > 1 ? '?page=$p' : ''}',
          (b) => '$b/?page=$p',
        ];
      case 'stripchat':
        const genderTags = {'girls', 'male', 'men', 'trans', 'couples'};
        if (!genderTags.contains(tagId)) {
          // 主题标签（含"最新"）只认 SSR 主题页；绝不追加 girls API 兜底
          // （否则分类页与"女"完全重复，正是用户看到的串类 bug）。
          return [
            (b) => '$b/girls/$tagId/',
            (b) => '$b/$tagId/',
            (b) => '$b/tags/$tagId/',
          ];
        }
        final offset = (p - 1) * 60;
        // models API 的 primaryTag 只接受性别组：girls/couples/men/trans；
        // sortBy 只接受 stripRanking（newModels 等值会 400）。
        final spTag = switch (tagId) {
          'couples' => 'couples',
          'men' || 'male' => 'men',
          'trans' => 'trans',
          _ => 'girls',
        };
        return [
          (b) =>
              '$b/api/front/models?limit=60&offset=$offset&primaryTag=$spTag&sortBy=stripRanking',
          (b) =>
              '$b/api/front/models?limit=60&offset=$offset&primaryTag=$spTag',
        ];
      case 'chaturbate':
        // 性别组仍由服务器过滤，一页即可。
        const genderTags = {'female', 'popular', 'hot', 'couples', 'male', 'trans'};
        if (!genderTags.contains(tagId)) {
          // 主题标签（新/亚/大胸…）的 API 参数会被忽略，_fetchChaturbateApi
          // 已改为扫多页后客户端过滤。这里绝不能再拿同一份"热门女生榜"
          // 当 HTML 兜底，否则分类页又会退化成"女"页的重复内容。
          return const <String Function(String)>[];
        }
        final categoryQuery = switch (tagId) {
          'couples' => '&genders=c',
          'trans' => '&genders=t',
          'male' => '&genders=m',
          _ => '&genders=f',
        };
        return [
          (b) =>
              '$b/api/ts/roomlist/room-list/?limit=90&offset=${(p - 1) * 90}$categoryQuery',
        ];
      case 'ixxx':
        // 聚合站：榜单页（首页卡）+ 分类页 /zh/c/{slug}，均支持 ?page=N 翻页。
        // 2026-10 重新捕获：/zh/popular、/zh/new、/zh/rating、/zh/c/{slug}。
        return [
          if (tagId == 'hot') (b) => '$b/zh/popular?page=$p',
          if (tagId == 'new') (b) => '$b/zh/new?page=$p',
          if (tagId == 'best') (b) => '$b/zh/rating?page=$p',
          if (tagId == 'asian') (b) => '$b/zh/c/asian?page=$p',
          (b) => '$b/zh/c/$tagId?page=$p',
          (b) => '$b/zh/popular?page=$p',
        ];
      case 'fuq':
      case 'qorno':
        // 2026-10-28 实测：FuQ/Qorno 与 iXXX 虽同模板但路径族不同——分
        // 类页是 /category/{slug}?page=N（/zh/c/… 是 iXXX 专属，喂给
        // Qorno/FuQ 全部 404 由站点回跳首页 → 用户侧表现为“所有标签
        // 都是同一批内容”）。榜单页 /popular?/new?/rating 直接吃 ?page=N。
        return [
          if (tagId == 'hot') (b) => '$b/popular?page=$p',
          if (tagId == 'new') (b) => '$b/new?page=$p',
          if (tagId == 'best') (b) => '$b/rating?page=$p',
          (b) => '$b/category/$tagId?page=$p',
          (b) => '$b/search/$tagId',
          (b) => '$b/popular?page=$p',
        ];
      case 'pornkai':
        // 搜索聚合站：/videos?q={词} 即完整结果流（无 ?page 分页），首页
        // 自带一大列 /view?key= 卡（先入页面，翻页则换词重搜）。
        return [
          if (tagId == 'hot') (b) => '$b/',
          if (tagId == 'new') (b) => '$b/videos?q=new',
          if (tagId == 'asian') (b) => '$b/videos?q=asian',
          if (tagId == 'best') (b) => '$b/videos?q=best',
          (b) => '$b/videos?q=$tagId',
          (b) => '$b/',
        ];
      case 'tubesafari':
        // 搜索聚合站：/search/{tag} 结果页是 /video?id= 卡流（无 ?page 分
        // 页，首页词云就是推荐标签）。
        return [
          if (tagId == 'hot') (b) => '$b/',
          if (tagId == 'new') (b) => '$b/search/new',
          if (tagId == 'asian') (b) => '$b/search/asian',
          if (tagId == 'best') (b) => '$b/search/best',
          (b) => '$b/search/$tagId',
          (b) => '$b/',
        ];
      case 'hotsextube':
        // 分类卡流：/categories/{slug}/N.html 逐页翻页；首页在最前有
        // 一列 /o.php 卡（未知 slug 会被站点回跳到首页，天然兜底）。
        return [
          if (tagId == 'hot') (b) => '$b/',
          (b) => '$b/categories/$tagId/$p.html',
          (b) => '$b/',
        ];
      default:
        return [
          (b) => '$b/videos?page=$p&sort=$tagId',
          (b) => '$b/?page=$p&sort=$tagId',
        ];
    }
  }

  List<String Function(String base)> _searchPaths(
    SiteDef site,
    String enc,
    int page,
  ) {
    final p = page < 1 ? 1 : page;
    final segment = enc.replaceAll('+', '%20');
    switch (site.parserId ?? site.id) {
      case 'xnxx':
        return [
          (b) => '$b/search/$segment${p > 1 ? '/${p - 1}' : ''}',
        ];
      case 'xhamster':
        return [(b) => '$b/search/$segment${p > 1 ? '?page=$p' : ''}'];
      case 'eporner':
        return [(b) => '$b/search/$segment/${p > 1 ? '$p/' : ''}'];
      case 'freeporn':
        return [
          (b) => '$b/search/$enc?page=$p',
          (b) => '$b/videos?search=$enc&page=$p',
        ];
      case 'spankbang':
        return [(b) => '$b/s/$enc/${p > 1 ? '$p/' : ''}'];
      case 'jable':
        return [(b) => '$b/search/$segment/${p > 1 ? '$p/' : ''}'];
      case 'missav':
        return [(b) => '$b/search/$enc?page=$p'];
      case 'youporn':
        return [(b) => '$b/search/?query=$enc&page=$p'];
      case 'redtube':
        return [(b) => '$b/?search=$enc&page=$p'];
      case 'tnaflix':
        return [
          (b) => '$b/search?what=$enc&page=$p',
          (b) => '$b/search/$enc/$p',
        ];
      case 'javmix':
      case 'javgg':
      case 'bestjavporn':
        return [(b) => '$b/page/$p/?s=$enc', (b) => '$b/?s=$enc&paged=$p'];
      case 'av01':
        return [
          (b) => '$b/api/v1/videos/search?q=$enc&page=$p&limit=40',
          (b) => '$b/search?q=$enc&page=$p',
        ];
      case '7mmtv':
        return [
          (b) => '$b/zh/search?q=$enc&page=$p',
          (b) => '$b/zh/search/$enc/$p.html',
        ];
      case 'supjav':
        // 搜索形态未实证，双路径试探；页面是 CF 挑战时走 WebView 兜底。
        return [(b) => '$b/search?keywords=$enc', (b) => '$b/?s=$enc'];
      case '123av':
        return [
          (b) => '$b/en/search?q=$enc&page=$p',
          (b) => '$b/search?q=$enc&page=$p',
          (b) => '$b/en/tags/$enc',
        ];
      case 'pornbest':
        // 2026-10-30 实证：表单 action=/node/search，title= 关键词。
        // 搜索页无静态卡（Vue 水合），静态解析失败会走 WebView 渲染兜底。
        return [(b) => '$b/node/search?title=$enc'];
      case 'md91':
        // 2026-11 实证：GET /index.php/vod/search/page/{p}/wd/{enc}.html
        // 直接返回完整结果流（页面表单是 POST，但 GET 同效且可翻页）。
        return [(b) => '$b/index.php/vod/search/page/$p/wd/$segment.html'];
      case 'ro85':
        // KVS search paginates using both offsets. /search/{q}/2/ is a 404.
        final suffix = p > 1 ? '?from_videos=$p&from_albums=$p' : '';
        return [(b) => '$b/search/$segment/$suffix'];
      case 'papalah':
        // 2026-11 实证：/?q={enc}&page=N（结果页有 ?&q=&page= 分页）。
        return [(b) => '$b/?q=$enc${p > 1 ? '&page=$p' : ''}'];
      case 'fangsung':
        // 2026-11 实证：GET /a片/search?query={enc}&page=N 出结果流
        // （表单即此形态；/a片/search/{词} 路径形式同效）。
        return [(b) => '$b/a%E7%89%87/search?query=$enc&page=$p'];
      case 'our55':
      case 'xqq88':
        return [
          (b) => '$b/search.html?wd=$enc${p > 1 ? '&page=$p' : ''}',
          (b) => '$b/search/?wd=$enc&page=$p',
          (b) => '$b/?wd=$enc&page=$p',
        ];
      case 'ixxx':
        // /zh/search/{enc}?page=N：即站点自带搜索（rel=next 同款格式）。
        return [(b) => '$b/zh/search/$enc?page=$p'];
      case 'fuq':
      case 'qorno':
        // 2026-10-28 实测：/search/{enc}?page=N 即站内搜索结果流（词串
        // 也常直接命中真分类，/category/{enc} 命中时同卡流）。落后的
        // /zh/search 只在 iXXX 有效，喂给 Qorno/FuQ 都是 404。
        return [
          (b) => '$b/search/$enc${p > 1 ? '?page=$p' : ''}',
          (b) => '$b/category/$enc',
        ];
      case 'pornkai':
        // 搜索聚合站：/videos?q={enc}（无分页）。
        return [(b) => '$b/videos?q=$enc'];
      case 'tubesafari':
        return [(b) => '$b/search/$enc'];
      case 'hotsextube':
        // 2026-10-28 实测：/search.php 其实是 NudeVista 聚合入口（结果页
        // 没有任何 /o.php 卡，通用解析抓不到）；/search/{enc}/1.html 也已
        // 404。关键词按 分类页处理：/categories/{enc}/1.html（未知关键词
        // 由站点回跳首页卡流兜底）。
        return [(b) => '$b/categories/$segment/$p.html'];
      default:
        return [
          (b) => '$b/search?q=$enc&page=$p',
          (b) => '$b/search/$enc',
          (b) => '$b/?s=$enc',
          (b) => '$b/search.html?wd=$enc',
        ];
    }
  }

  static final _hdLabel = RegExp(
    r'\b(?:hd|full[ -]?hd|uhd|[48]k|high[ -]definition|(?:720|1080|1440|2160)p?)\b',
    caseSensitive: false,
  );

  List<VideoItem> _parseLiveJson(
      String raw, String base, Set<String> seen, SiteDef site,
      {String? tagId}) {
    final decoded = jsonDecode(raw);
    final rooms = decoded is Map
        ? decoded[site.isStripchat ? 'models' : 'rooms']
        : decoded;
    if (rooms is! List) throw PhubException('${site.name} 直播列表格式不匹配');
    return _parseLiveModels(rooms, base, seen, site, tagId: tagId);
  }

  List<VideoItem> _parseLiveModels(
    dynamic decoded, String base, Set<String> seen, SiteDef site, {
    String? tagId,
    bool search = false,
  }) {
    final out = <VideoItem>[];
    final limit = search ? 200 : 80;

    String? stringValue(Map<String, dynamic> map, List<String> keys) {
      for (final key in keys) {
        final value = map[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
      return null;
    }

    String? nestedStringValue(dynamic value) {
      if (value is String && value.trim().isNotEmpty) return value.trim();
      if (value is Map) {
        final map = Map<String, dynamic>.from(value);
        for (final nestedKey in const [
          'src',
          'url',
          'href',
          'path',
          'image',
          'thumb',
          'thumbnail',
        ]) {
          final nested = nestedStringValue(map[nestedKey]);
          if (nested != null && nested.isNotEmpty) return nested;
        }
        for (final nestedValue in map.values) {
          final nested = nestedStringValue(nestedValue);
          if (nested != null && nested.isNotEmpty) return nested;
        }
      } else if (value is List) {
        for (final nestedValue in value) {
          final nested = nestedStringValue(nestedValue);
          if (nested != null && nested.isNotEmpty) return nested;
        }
      }
      return null;
    }

    String? firstNestedString(Map<String, dynamic> map, List<String> keys) {
      for (final key in keys) {
        final value = nestedStringValue(map[key]);
        if (value != null && value.isNotEmpty) return value;
      }
      return null;
    }

    bool falseValue(dynamic value) =>
        value == false || value == 0 || value == '0' || value == 'false';

    bool trueValue(dynamic value) =>
        value == true || value == 1 || value == '1' || value == 'true';

    String categoryText(Map<String, dynamic> map) {
      final values = <String>[];
      void collect(dynamic value) {
        if (value is String || value is num || value is bool) {
          values.add('$value');
        } else if (value is List) {
          for (final entry in value) {
            collect(entry);
          }
        } else if (value is Map) {
          for (final entry in value.values) {
            collect(entry);
          }
        }
      }

      for (final key in const [
        'tags',
        'tag_list',
        'room_tags',
        'roomTags',
        'categories',
        'category',
        'room_subject',
        'location',
        'country',
        'ethnicity',
      ]) {
        collect(map[key]);
      }
      return values.join(' ').toLowerCase();
    }

    bool matchesChaturbateCategory(Map<String, dynamic> map) {
      if (!site.isChaturbate || search) return true;
      final requested = tagId ?? 'female';
      final gender = (map['gender'] ?? map['broadcast_gender'] ?? '')
          .toString()
          .toLowerCase();
      if (requested == 'couples') {
        // Do not accept an unclassified room here. Some endpoints silently
        // ignore category parameters; accepting an empty gender would then
        // duplicate the female tab into the couples tab.
        return gender == 'c' ||
            gender.contains('couple') ||
            gender.contains('pair');
      }
      if (requested == 'male') {
        return gender == 'm' || gender == 'male';
      }
      // The room-list query still uses genders=t, but current results use s.
      final isTrans = gender == 's' || gender == 't' || gender.contains('trans');
      if (requested == 'trans') return isTrans;
      if (gender == 'm' ||
          gender == 'c' ||
          gender == 'male' ||
          isTrans ||
          gender.contains('couple')) {
        return false;
      }
      if (requested == 'new') {
        final secondsOnline = int.tryParse(
              (map['seconds_online'] ?? map['secondsOnline'] ?? '').toString(),
            ) ??
            0;
        return trueValue(map['is_new'] ?? map['isNew'] ?? map['new_model']) ||
            (secondsOnline > 0 && secondsOnline <= 7200) ||
            categoryText(map).contains('new');
      }
      if (requested == 'asian') {
        final text = categoryText(map);
        return text.contains('asian') ||
            text.contains('japanese') ||
            text.contains('korean') ||
            text.contains('chinese');
      }
      if (requested == 'outdoor') {
        final text = categoryText(map);
        return text.contains('outdoor') ||
            text.contains('outdoors') ||
            text.contains('outside') ||
            text.contains('nature') ||
            text.contains('public');
      }
      if (requested == 'hd') {
        return _hdLabel.hasMatch(categoryText(map)) ||
            trueValue(map['is_hd'] ?? map['isHd'] ?? map['hd']);
      }
      if (requested != 'female' && requested != 'popular' && requested != 'hot') {
        return categoryText(map).contains(requested);
      }
      return true;
    }

    void visit(dynamic node) {
      if (out.length >= limit) return;
      if (node is List) {
        for (final child in node) {
          visit(child);
          if (out.length >= limit) break;
        }
        return;
      }
      if (node is! Map) return;
      final map = Map<String, dynamic>.from(node);
      var username = stringValue(map, const [
        'username',
        'user__username',
        'login',
        'modelName',
      ]);
      final hasModelSignal = map.keys.any(const {
        'current_show',
        'room_status',
        'status',
        'gender',
        'image',
        'image_url',
        'image_url_360x270',
        'previewUrlThumbSmall',
        'avatarUrl',
      }.contains);
      if (username == null && hasModelSignal) {
        username = stringValue(map, const ['room', 'slug']);
      }

      if (username != null &&
          _reUsername.hasMatch(username)) {
        if (trueValue(map['has_password'] ?? map['hasPassword']) ||
            (search && trueValue(map['isRecommended']))) {
          return;
        }
        if (!matchesChaturbateCategory(map)) return;
        final online = map['is_online'] ?? map['isOnline'] ?? map['online'];
        final isLive = map['isLive'] ?? map['is_live'];
        final status = (stringValue(map, const [
                  'current_show',
                  'room_status',
                  'showStatus',
                  'status',
                ]) ??
                '')
            .toLowerCase();
        // 收费/非公开展示过滤分两层：Stripchat 的状态值是 public /
        // privateShow / groupShow（含 ticket 门票秀）等，此前按 "private/
        // group" 子串匹配对不上（大小写/驼峰都不含），收费频道会混进信息流
        // 点进去却看不了——用白名单只放行公开直播。其他站点（chaturbate
        // 等）状态值是完整单词，继续用原子串黑名单，行为不变。
        const publicStatuses = ['public', 'free', 'live', ''];
        const blockedStatuses = [
          'offline',
          'private',
          'away',
          'hidden',
          'password',
          'group',
          'spy',
          'closed',
        ];
        final stripchatSite = site.isStripchat;
        final statusBlocked = stripchatSite
            ? !publicStatuses.contains(status)
            : blockedStatuses.any(status.contains);
        final liveBlocked = stripchatSite && isLive != null && !trueValue(isLive);
        final blocked =
            falseValue(online) || statusBlocked || liveBlocked;
        final stripchatOnline = !site.isStripchat ||
            online == true ||
            online == 1 ||
            online == '1' ||
            online == 'true';
        if (!blocked && stripchatOnline) {
          final key = username.toLowerCase();
          final streamValue = site.isStripchat
              ? stringValue(map, const [
                  'streamName',
                  'stream_name',
                  'hlsStreamName',
                ])
              : stringValue(map, const [
                  'hlsPlaylist',
                  'hlsStreamUrl',
                  'hls_source',
                  'hlsSource',
                  'streamName',
                  'stream_name',
                  'hlsStreamName',
                ]);
          if (streamValue != null) {
            // 有界缓存：长会话里每个 feed 解析都会写这里，不设上限会无界
            // 增长（其余缓存均有上限）。写满后随机淘汰一行——条目只是
            // 详情页加速键，丢了重抓即可。
            if (_liveStreamNames.length >= 600) {
              _liveStreamNames.remove(_liveStreamNames.keys.first);
            }
            _liveStreamNames['${site.id}:$key'] = streamValue;
          }
          if (seen.add(key)) {
            final thumb = firstNestedString(map, const [
                  'default_thumb',
                  'defaultThumb',
                  'image_url_360x270',
                  'imageUrl360x270',
                  'previewUrlThumbSmall',
                  'preview_url_thumb_small',
                  'preview_url',
                  'previewUrl',
                  'preview',
                  'image_url_720x540',
                  'imageUrl720x540',
                  'image_url_180x135',
                  'imageUrl180x135',
                  'image_url',
                  'imageUrl',
                  'snapshotUrl',
                  'snapshot_url',
                  'thumbnail_url',
                  'thumbnailUrl',
                  'thumbnail',
                  'thumb',
                  'thumb_url',
                  'thumbUrl',
                  'room_img',
                  'roomImg',
                  'profile_image',
                  'profileImage',
                  'avatarUrl',
                  'avatar_url',
                  'image',
                  'img',
                ]);
            final title = stringValue(
                  map,
                  const ['display_name', 'displayName', 'title'],
                ) ??
                username;
            final fallbackThumb = site.isChaturbate
                ? 'https://roomimg.stream.highwebmedia.com/ri/${Uri.encodeComponent(username.toLowerCase())}.jpg'
                : null;
            out.add(
              VideoItem(
                url: '$base/$username',
                title: title,
                duration: 'LIVE',
                thumb: _normalizeLiveThumb(thumb ?? fallbackThumb, base),
              ),
            );
          }
        }
        // A model object can contain room/chat metadata with more name-like
        // fields. Never recurse into it and accidentally create fake rooms.
        return;
      }

      // Ignore nested chat metadata and recommendations.
    }

    visit(decoded);
    return out;
  }

  String? _normalizeLiveThumb(String? raw, String base) {
    if (raw == null || raw.trim().isEmpty) return null;
    var value = raw.replaceAll(r'\/', '/').trim();
    if (value.startsWith('//')) value = 'https:$value';
    if (!value.startsWith('http')) value = _abs(base, value);
    return value;
  }

  List<VideoItem> _parseList(
    String html,
    String base,
    Set<String> seen,
    SiteDef site,
  ) {
    final out = <VideoItem>[];
    // Eporner 分类页卡是 `<div class="mb">`（内层 class 都不含通用切分词），
    // 通用切分会把整页切在导航/侧栏上，标题和缩略图容易串卡。官方 API 又
    // 没有分类参数，所以分类页单独按真实卡片结构解析。
    if ((site.parserId ?? site.id) == 'eporner') {
      final parsed = _parseEpornerList(html, base, seen);
      if (parsed.isNotEmpty) return parsed;
    }
    // 91MD（MacCMS ym005_pc）：卡片是 <li> 块（img src 直链、标题在 alt），
    // div 切分对 <li> 模板不稳，按字面 <li> 边界整卡解析。
    if ((site.parserId ?? site.id) == 'md91') {
      final parsed = _parseMacCmsLiList(html, base, seen);
      if (parsed.isNotEmpty) return parsed;
    }
    // qiAV：卡片是 <a href="/video/{id}.html"> 包 <li> 的非常规结构，真缩略
    // 图在非标准 img= 属性（src= 是 loading 占位图），按卡面 <a> 边界解析。
    if ((site.parserId ?? site.id) == 'qinav') {
      final parsed = _parseQinavList(html, base, seen);
      if (parsed.isNotEmpty) return parsed;
    }
    // fangsung：Bootstrap 卡 `<a href="/a片/…"><div class="card bg-dark…">`，
    // "card" 词把 <a> 与卡体切进不同块（首卡 <a> 会单独成块出杂卡），
    // 按卡面 <a href=/a片/…> 边界整卡解析，标题取 h5.card-title（比 img
    // alt 更完整），缩略图在 data-src。
    if ((site.parserId ?? site.id) == 'fangsung') {
      final parsed = _parseFangsungList(html, base, seen);
      if (parsed.isNotEmpty) return parsed;
    }
    // Collect href candidates that look like video pages
    final hrefRe = _reListHref;
    final titleRe = _reListTitle;
    final imgRe = _reListImg;

    // Split into rough cards by common wrappers
    var chunks = html.split(_reListSplitDiv);
    if (chunks.length < 3) {
      chunks = html.split(_reListSplitHref);
    }

    // 包裹式布局（<a href=…><div class=thumb>…）里，当前卡片的 href 在上
    // 一块末尾、本块尾部又挂着下一张卡的开头锚点：紧贴块尾的 <a> 属于下
    // 一卡（交给下一块），尾部其余 href 仍属本卡。旧逻辑整块扫 href，会把
    // 下一卡的 href 配到本卡标题上、丢掉一半卡片。
    List<String> pendingHrefs = const <String>[];
    for (var chunkIndex = 0; chunkIndex < chunks.length; chunkIndex++) {
      final chunk = chunks[chunkIndex];
      if (chunk.length < 40 || chunk.length > 12000) continue;
      final lastClose = chunk.lastIndexOf('</div>');
      final ownPart = lastClose < 0 ? chunk : chunk.substring(0, lastClose + 6);
      final tail = lastClose < 0 ? '' : chunk.substring(lastClose + 6);
      String? href;
      for (final m in hrefRe.allMatches(ownPart)) {
        final h = m.group(1)!;
        if (_looksLikeVideoPath(h, site)) {
          href = h;
          break;
        }
      }
      String? tailOwnHref;
      var nextPending = const <String>[];
      if (tail.isNotEmpty) {
        final tailMatches = hrefRe
            .allMatches(tail)
            .where((m) => _looksLikeVideoPath(m.group(1)!, site))
            .toList();
        if (tailMatches.isNotEmpty) {
          final openerAtEnd = _reTagOpen.hasMatch(tail);
          if (openerAtEnd && tailMatches.length == 1) {
            nextPending = <String>[tailMatches.first.group(1)!];
          } else if (openerAtEnd) {
            // 尾部以 <a 开头但带了多个 href：第一个属于下个卡片的 opener，
            // 其余的是本卡片包裹块里漏进 tail 的自有链接，不能整批丢弃
            // （否则共享尾块的每第二张卡片丢 href 被跳过）。
            nextPending = <String>[
              for (final m in tailMatches.skip(1)) m.group(1)!,
            ];
            tailOwnHref = tailMatches.first.group(1)!;
          } else {
            tailOwnHref = tailMatches.first.group(1)!;
            // 非 opener 结尾的 tail 若带多个视频 href，第一个归本卡片，
            // 剩余的顺延给后续卡片，同样避免整批丢弃。
            if (tailMatches.length > 1) {
              nextPending = <String>[
                for (final m in tailMatches.skip(1)) m.group(1)!,
              ];
            }
          }
        }
      }
      href ??= tailOwnHref;
      if (href == null && pendingHrefs.isNotEmpty) {
        href = pendingHrefs.first;
      }
      pendingHrefs = nextPending;
      if (href == null) continue;
      var abs = _abs(base, href);
      // 聚合站：卡片 href 是混淆跳转，直接把它解成合作播放站 URL，后续
      // 详情/播放都按外站页处理（解不开就保留原始链接兜底）。
      // iXXX 族 = /out/?l=<msgpack 帧>；hot-sex-tube = /o.php?...&u=<base64url>。
      final ptype = site.parserId ?? site.id;
      final outDecode = ptype == 'ixxx' || ptype == 'fuq' || ptype == 'qorno'
          ? _decodeIxxxOutUrl(abs)
          : ptype == 'hotsextube'
              ? _decodeHotsextubeOutUrl(abs)
              : null;
      if (outDecode != null) {
        if (_aggPromoLandpage(outDecode)) {
          // 付费站推广/联盟落地页不是视频正文（免费侧永远播放失败），
          // 整卡丢弃——只是货架里把这个词删掉，不打断解析。
          continue;
        }
        abs = outDecode;
      }
      // 只去 fragment，保留 query：/video?id=N 型站点的身份全靠 query，
      // 剥掉会把整页视频塌缩成一条。
      final key = abs.split('#').first;
      if (!seen.add(key)) continue;

      String? title;
      final tm = titleRe.firstMatch(chunk);
      if (tm != null) {
        title = _cleanTitle(tm.group(1)!);
      }
      if (title == null || title.length < 2) {
        final aText = _reTagText.firstMatch(chunk);
        if (aText != null) title = _cleanTitle(aText.group(1)!);
      }
      // 新聚合站（pornkai/tubesafari/hotsextube）卡片没有 title 属性，
      // 标题在 img alt / 卡内文本里；alt 兜底放在宽匹配之后、slug 之前。
      if ((title == null || title.length < 2) &&
          (ptype == 'pornkai' ||
              ptype == 'tubesafari' ||
              ptype == 'hotsextube')) {
        final am = _reImgAlt.firstMatch(chunk);
        if (am != null) title = _cleanTitle(am.group(1)!);
      }
      if (title == null || title.length < 2) {
        final slug =
            key.split('?').first.split('/').where((e) => e.isNotEmpty).last;
        // 裸 % / 截断转义会让 decodeComponent 抛 ArgumentError，一条坏链接
        // 不能拖垮整个列表解析 —— 解不开就原样兜底。
        String decoded;
        try {
          decoded = Uri.decodeComponent(slug);
        } catch (_) {
          decoded = slug;
        }
        title = decoded.replaceAll(_reSlugDash, ' ').trim();
      }
      if (title.length < 2) continue;
      if (_isJunkTitle(title)) continue;

      String? thumb;
      // RedTube 列表图真实地址在 data-o_thumb 上（路径不含图片扩展名，
      // 通用候选会因验收规则漏掉）；src 只是 base64 占位。HTML 属性里的
      // &amp; 必须还原，否则 CDN 签名参数名会变成 amp;validto。
      if (ptype == 'redtube') {
        final rt = _reRedtubeOThumb.firstMatch(chunk);
        if (rt != null) {
          thumb = _normalizeThumbUrl(
            rt.group(1)!.replaceAll('&amp;', '&'),
            base,
          );
        }
      }
      final im = imgRe.firstMatch(chunk);
      if (thumb == null && im != null) {
        thumb = _normalizeThumbUrl(im.group(1), base);
      }
      thumb ??= _extractThumbFromChunk(chunk, base);
      if (thumb == null && chunkIndex + 1 < chunks.length) {
        thumb ??= _extractThumbFromChunk(
          '$chunk${chunks[chunkIndex + 1]}',
          base,
        );
      }
      final duration = _extractDurationFromChunks(chunks, chunkIndex, chunk);

      out.add(
        VideoItem(
          url: abs,
          title: title,
          duration: duration ?? '-',
          thumb: thumb,
        ),
      );
      if (out.length >= 80) break;
    }
    return out;
  }

  /// Eporner 分类/搜索页：每张卡是 `<div class="mb">`，内部依次是
  /// `/video-<id>/` 链接、`img src` 缩略图、`p.mbtit` 标题、`span.mbtim`
  /// 时长。按卡片字面切分，避免通用切词把相邻卡拼在一起。
  List<VideoItem> _parseEpornerList(
    String html,
    String base,
    Set<String> seen,
  ) {
    final out = <VideoItem>[];
    for (final part in html.split('<div class="mb"').skip(1)) {
      final href = _reEpornerCardHref.firstMatch(part)?.group(1);
      if (href == null) continue;
      final abs = _abs(base, href);
      final key = abs.split('#').first;
      if (!seen.add(key)) continue;
      var title = _reEpornerCardTitle.firstMatch(part)?.group(1);
      title ??= _reEpornerCardAlt.firstMatch(part)?.group(1);
      final clean = _cleanTitle(title ?? '');
      if (clean.length < 2 || _isJunkTitle(clean)) continue;
      final thumb = _reEpornerCardThumb.firstMatch(part)?.group(1);
      final duration = _reEpornerCardDur
          .firstMatch(part)
          ?.group(1)
          ?.trim();
      out.add(
        VideoItem(
          url: abs,
          title: clean,
          duration: duration == null || duration.isEmpty ? '-' : duration,
          thumb: _normalizeThumbUrl(thumb, base),
        ),
      );
      if (out.length >= 80) break;
    }
    return out;
  }

  /// 啪啪啦（自研 CMS）：播放页 `<source src="">` 空壳，真实 mp4 由页内
  /// 混淆 JS 块拼装——`const _HEX=[片段,…]`（片段本身是 URL 编码的乱序
  /// 拼块）、`const _PERM=[数字,…]`，循环 `parts[perm.indexOf(i)]` 依序拼
  /// 接 → `decodeURIComponent` → 去掉页内 `.replace('TOKEN','')` 指名的
  /// 随机 token。已对拍 3 条视频（109243/109242/109240）全部解出
  /// media.sslah.com 直链（mp4 免 Referer，播放器默认 UA 头即可）。
  List<StreamQuality> _extractPapalahStreams(String html, String pageUrl) {
    final block = _rePapalahObfBlock.firstMatch(html);
    if (block == null) return const [];
    final parts = block
        .group(1)!
        .split(',')
        .map((e) => e.trim().replaceAll('"', '').replaceAll("'", ''))
        .toList();
    final perm = block
        .group(2)!
        .split(',')
        .map((e) => int.tryParse(e.trim()) ?? -1)
        .toList();
    if (parts.isEmpty || perm.isEmpty) return const [];
    final buf = StringBuffer();
    for (var i = 0; i < perm.length; i++) {
      final idx = perm.indexOf(i);
      if (idx < 0 || idx >= parts.length) return const [];
      buf.write(parts[idx]);
    }
    String url;
    try {
      url = Uri.decodeComponent(buf.toString());
    } catch (_) {
      url = buf.toString();
    }
    final token = _rePapalahStripToken.firstMatch(html)?.group(1);
    if (token != null && token.isNotEmpty) {
      url = url.replaceFirst(token, '');
    }
    final low = url.toLowerCase();
    if (!low.startsWith('http')) return const [];
    if (!low.contains('.mp4') && !low.contains('.m3u8')) return const [];
    if (_isPreviewUrl(url)) return const [];
    return [
      StreamQuality(width: 854, height: 480, url: url, referer: pageUrl),
    ];
  }

  /// 91MD（MacCMS）：桌面模板（ym005_pc）每张卡是一个 `<li>`，内部
  /// `p.img > img`（src 直链、alt = 完整标题）+ 空锚
  /// `<a href="/index.php/vod/play/id/…/nid/….html">` + `<p>` 标题文本 +
  /// `<i>` 日期 + `<strong>N观看`；移动 UA 切 WAP 模板（ym005_wap），卡是
  /// `<div class="video-item">`（`<a href=…>` 包 `<div class="log"><img>`、
  /// `<div class="title">`、`<div class="time">日期`）。两模板都没有时长
  /// 角标，只有发布日期 —— 用独立角标展示日期。
  List<VideoItem> _parseMacCmsLiList(
    String html,
    String base,
    Set<String> seen,
  ) {
    final out = <VideoItem>[];
    for (final chunk in html.split(_reMacCmsCard)) {
      if (chunk.length < 60) continue;
      final href = _reMacCmsPlayHref.firstMatch(chunk)?.group(1);
      if (href == null) continue;
      final abs = _abs(base, href);
      final key = abs.split('#').first;
      if (!seen.add(key)) continue;
      var title =
          _cleanTitle(_reImgAlt.firstMatch(chunk)?.group(1) ?? '');
      if (title.length < 2) {
        final tm = _reTagText.firstMatch(chunk);
        if (tm != null) title = _cleanTitle(tm.group(1)!);
      }
      if (title.length < 2 || _isJunkTitle(title)) continue;
      final dm = _reMacCmsDate.firstMatch(chunk);
      final date = dm?.group(1) ?? dm?.group(2);
      out.add(
        VideoItem(
          url: abs,
          title: title,
          badge: date == null ? null : '发布 $date',
          thumb: _extractThumbFromChunk(chunk, base),
        ),
      );
      if (out.length >= 80) break;
    }
    return out;
  }

  /// qiAV（自研 PHP CMS）：每张卡是 `<a href="/video/{id}.html">` 包
  /// `<li class="image">`（img src=loading 占位、真图在 img= 属性、
  /// `<span class="note">` 时长）+ `<li class="title">` 标题文本。按卡面
  /// `<a href=/video/…>` 边界切分；`<li class="view">` 在 </a> 之后，落到
  /// 本块尾部但不影响按序取首个 href/img/标题。
  List<VideoItem> _parseQinavList(
    String html,
    String base,
    Set<String> seen,
  ) {
    final out = <VideoItem>[];
    for (final chunk in html.split(_reQinavCard)) {
      if (chunk.length < 60) continue;
      final href = _reQinavHref.firstMatch(chunk)?.group(1);
      if (href == null) continue;
      final abs = _abs(base, href);
      final key = abs.split('#').first;
      if (!seen.add(key)) continue;
      final title = _cleanTitle(_reQinavTitle.firstMatch(chunk)?.group(1) ??
          _reImgAlt.firstMatch(chunk)?.group(1) ??
          '');
      if (title.length < 2 || _isJunkTitle(title)) continue;
      var thumb = _reQinavImg.firstMatch(chunk)?.group(1);
      thumb ??= _extractThumbFromChunk(chunk, base);
      final dur = _reQinavDur.firstMatch(chunk)?.group(1)?.trim();
      out.add(
        VideoItem(
          url: abs,
          title: title,
          duration: dur == null || dur.isEmpty ? '-' : dur,
          thumb: _normalizeThumbUrl(thumb, base),
        ),
      );
      if (out.length >= 80) break;
    }
    return out;
  }

  /// fangsung（自研 PHP）：卡是 `<a href="…/a片/…">` + Bootstrap
  /// `<div class="card bg-dark text-light h-100">`（img data-src=真图、
  /// src=base64 占位、alt=截断标题）+ `<h5 class="card-title">` 全标题 +
  /// 标签 badge 链（无时长角标）。按卡面 `<a href=/a片/…>` 边界整卡解析。
  List<VideoItem> _parseFangsungList(
    String html,
    String base,
    Set<String> seen,
  ) {
    final out = <VideoItem>[];
    for (final chunk in html.split(_reFangsungCard)) {
      if (chunk.length < 60) continue;
      final href = _reFangsungHref.firstMatch(chunk)?.group(1);
      if (href == null) continue;
      final abs = _abs(base, href);
      final key = abs.split('#').first;
      if (!seen.add(key)) continue;
      final title = _cleanTitle(_reFangsungTitle.firstMatch(chunk)?.group(1) ??
          _reImgAlt.firstMatch(chunk)?.group(1) ??
          '');
      if (title.length < 2 || _isJunkTitle(title)) continue;
      final thumb = _extractThumbFromChunk(chunk, base);
      out.add(
        VideoItem(url: abs, title: title, duration: '-', thumb: thumb),
      );
      if (out.length >= 80) break;
    }
    return out;
  }

  bool _looksLikeVideoPath(String href, SiteDef site) {
    final h = href.toLowerCase();
    if (h.startsWith('javascript:') ||
        h.startsWith('#') ||
        h.startsWith('mailto:') ||
        h.contains('login') ||
        h.contains('signup') ||
        h.contains('register') ||
        h.contains('/tag/') ||
        h.contains('/tags/') ||
        h.contains('/category/') ||
        h.contains('/categories/') ||
        h.contains('/search') ||
        h.contains('/page/') ||
        h.endsWith('.css') ||
        h.endsWith('.js') ||
        h.endsWith('.xml') ||
        h.endsWith('.jpg') ||
        h.endsWith('.png')) {
      return false;
    }

    // Site-specific positive rules
    switch (site.parserId ?? site.id) {
      case 'jable':
        return _reJableVideo1.hasMatch(h) || _reJableVideo2.hasMatch(h);
      case 'missav':
        return _reMissavId.hasMatch(h) ||
            (_reMissavTail.hasMatch(h) &&
                !h.contains('/dm') &&
                h.split('/').where((e) => e.isNotEmpty).isNotEmpty);
      case 'javgg':
      case 'javmix':
      case 'bestjavporn':
        return _reJavFamily1.hasMatch(h) || _reJavFamily2.hasMatch(h);
      case '7mmtv':
        return h.contains('/content/') ||
            h.contains('_content/') ||
            h.contains('/cnplay/') ||
            h.contains('/enplay/') ||
            _re7mmtvContent.hasMatch(h) ||
            _re7mmtvHtml.hasMatch(h);
      case 'av01':
        return h.contains('/v/') ||
            h.contains('/video/') ||
            h.contains('/watch/');
      case 'spankbang':
        return _reSpankVideo1.hasMatch(h) ||
            _reSpankVideo2.hasMatch(h) ||
            _reSpankPlay.hasMatch(h);
      case 'youporn':
        return _reWatchSlash.hasMatch(h) ||
            h.contains('/video?id=') ||
            _reYoupornId.hasMatch(h);
      case 'redtube':
        // Paths are often bare numeric IDs: /251932341
        final uri = Uri.tryParse(h);
        if (uri == null || uri.host.startsWith('help.')) return false;
        return _reRedtubeBare.hasMatch(uri.path) ||
            _reWatchSlash.hasMatch(uri.path) ||
            (uri.path == '/video' && uri.queryParameters.containsKey('id'));
      case 'tnaflix':
        return _reTnaflixPair.hasMatch(h) ||
            _reGenericViewVideo.hasMatch(h);
      case 'eporner':
        return h.contains('/video-') ||
            h.contains('/hd-porn/') ||
            _reGenericEmbed.hasMatch(h);
      case 'freeporn':
        // Directory of external tubes — accept outbound video-site links.
        return h.contains('xvideos.com') ||
            h.contains('xnxx.com') ||
            h.contains('pornhub.com') ||
            h.contains('xhamster.com') ||
            h.contains('redtube.com') ||
            h.contains('youporn.com') ||
            h.contains('spankbang.com') ||
            _reFreepornVideo.hasMatch(h);
      case 'our55':
      case 'xqq88':
        // /video/{32-hex}.html detail cards
        return _reOur55Card.hasMatch(h);
      case 'xhamster':
        return h.contains('/videos/') || _reXhamsterMovies.hasMatch(h);
      case 'xnxx':
        return _reXnxxVideo.hasMatch(h);
      case 'ixxx':
        // 聚合站：所有视频卡都挂 /out/?l=<base64 混淆外链>，分类/榜单/搜索
        // 页里再无其它视频形态 href；/zh/c/ 等分类跳转被上面的通用排除挡掉。
        return h.contains('/out/') && h.contains('?l=');
      case 'fuq':
      case 'qorno':
        // iXXX 同家族模板：同款 /out/?l= 卡。
        return h.contains('/out/') && h.contains('?l=');
      case 'pornkai':
        // /view?key={key} 详情卡；/videos?q=（词云/分类）被本 case 挡掉，
        // 通用排除不涉及 /view，需要这条正向规则。
        return h.contains('/view?key=') || h.contains('/view%3fkey=');
      case 'tubesafari':
        // /video?id={xv|xh|pl}<id> 详情卡；/search/… 词云被通用排除挡掉。
        return h.contains('/video?id=');
      case 'hotsextube':
        // /o.php?cat=&id=&u=<base64url 合作站> 外链卡。
        return h.contains('/o.php?');
      case 'supjav':
        // 视频卡 = /{digits}.html（可能带 /zh 前缀目录）。
        return h.endsWith('.html') && _reSupjavCard.hasMatch(h);
      case '123av':
        // /en/v/{code} 详情卡；其余值链被通用排除挡掉。
        return h.contains('/v/');
      case 'pornbest':
        // 2026-10-30 实证：卡是 /{纯数字}（/793507…）；旧 JAV 家族正则
        // (jav|video|movie|watch)+/xx-123 全不匹配真实卡 → 只剩一张杂链。
        return _rePbVideoPath.hasMatch(h);
      case 'md91':
        // MacCMS 播放卡：/index.php/vod/play/id/{id}/sid/{s}/nid/{n}.html；
        // 分类/分页（vod/type、page）由通用排除挡掉。
        return h.contains('/vod/play/');
      case 'qinav':
        // 视频卡 = /video/{id}.html（分类 /site/、标签 /tags/ 由通用排除挡掉）。
        return _reQinavVideo.hasMatch(h);
      case 'papalah':
        // 视频卡 = v/{id}/ 或 v/{id}/{URL编码标题slug}（相对路径无前导斜杠）。
        return _rePapalahVideo.hasMatch(h);
      case 'fangsung':
        // 视频卡 = /a片/{id}/{slug}（首页/搜索）或 /a片/{分类}/{slug}/{id}
        // （分类列表）；统一按 /a片/ 前缀识别。
        return h.contains('/a片/');
      case 'stripchat':
      case 'chaturbate':
        // room username path
        if (h.contains('/in/?')) return false;
        final parts = h.split('/').where((e) => e.isNotEmpty).toList();
        // join/注册页必须在"裸用户名"规则之前排除：'/join' 本身恰好满足
        // 用户名正则，放在后面就永远轮不到。
        if (parts.contains('join')) return false;
        if (parts.length == 1 && _reUsername.hasMatch(parts.first)) {
          return true;
        }
        return parts.isNotEmpty &&
            ![
              'female-cams',
              'male-cams',
              'couples',
              'tags',
              'accounts',
              'auth',
            ].contains(parts.first);
    }

    // Generic positive patterns
    if (_reFreepornVideo.hasMatch(h)) return true;
    if (_reGenericV.hasMatch(h)) return true;
    if (_reGenericWatch.hasMatch(h)) return true;
    if (_reGenericViewVideo.hasMatch(h)) return true;
    if (_reGenericEmbed.hasMatch(h)) return true;
    if (_reGenericMoviesClips.hasMatch(h)) return true;
    if (_reGenericId4.hasMatch(h) && h.split('/').length >= 3) {
      return true;
    }
    if (_reGenericDashedId.hasMatch(h)) return true;
    if (_reGenericUncensored.hasMatch(h)) return true;
    if (site.kind == SiteKind.live) {
      if (_reLiveBarePath.hasMatch(h) && !h.contains('.')) {
        return true;
      }
    }
    return false;
  }

  String _cleanTitle(String t) {
    return t
        .replaceAll('&#039;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(_reWhitespace, ' ')
        .trim();
  }

  bool _isJunkTitle(String t) {
    final low = t.toLowerCase();
    if (low.length < 2) return true;
    const junk = [
      'login',
      'sign up',
      'register',
      'cookie',
      'privacy',
      'home',
      'next',
      'prev',
      'logo',
      'menu',
      'search',
      'javascript',
    ];
    for (final j in junk) {
      if (low == j) return true;
    }
    return false;
  }

  String? _metaContent(String html, Set<String> names) {
    final tags = _reMetaTag.allMatches(html);
    for (final tag in tags) {
      final attrs = <String, String>{};
      for (final attr in _reHtmlAttr.allMatches(tag.group(0)!)) {
        attrs[attr.group(1)!.toLowerCase()] = attr.group(2)!;
      }
      final name =
          (attrs['property'] ?? attrs['name'] ?? attrs['itemprop'] ?? '')
              .toLowerCase();
      if (names.contains(name)) {
        final value = attrs['content']?.trim();
        if (value != null && value.isNotEmpty) return value;
      }
    }
    return null;
  }

  String? _extractTitle(String html) {
    final meta = _metaContent(html, {'og:title', 'twitter:title'});
    if (meta != null) return _cleanTitle(meta);
    final t = _reTitleTag.firstMatch(html);
    if (t != null) {
      var s = _cleanTitle(t.group(1)!);
      s = s.split(_reTitleSep).first.trim();
      if (s.length >= 2) return s;
    }
    return null;
  }

  String? _extractThumb(String html) {
    return _metaContent(html, {
      'og:image',
      'og:image:url',
      'twitter:image',
      'thumbnailurl',
    });
  }

  String? _resolvedThumb(String html, String pageUrl) {
    final thumb = _extractThumb(html);
    return _normalizeThumbUrl(thumb, pageUrl);
  }

  String? _normalizeThumbUrl(String? raw, String base) {
    if (raw == null) return null;
    var thumb = raw.replaceAll('&amp;', '&').replaceAll(r'\/', '/').trim();
    if (thumb.isEmpty) return null;
    if (thumb.startsWith('//')) thumb = 'https:$thumb';
    if (!thumb.startsWith('http')) thumb = _abs(base, thumb);
    final low = thumb.toLowerCase();
    if (low.startsWith('data:image/') ||
        low.contains('cover-placeholder') ||
        low.contains('placeholder') ||
        low.contains('blank') ||
        low.contains('spacer') ||
        low.contains('pixel') ||
        low.contains('default') ||
        low.contains('loading') ||
        low.contains('sprite') ||
        low.contains('noimage')) {
      return null;
    }
    return thumb;
  }

  String? _extractThumbFromChunk(String chunk, String base) {
    for (final pattern in _thumbCandidates) {
      for (final match in pattern.$1.allMatches(chunk)) {
        var raw = match.group(1)!.replaceAll(r'\/', '/').trim();
        if (pattern.$2) {
          raw = raw.split(',').first.trim().split(' ').first.trim();
        }
        var thumb = _normalizeThumbUrl(raw, base);
        if (thumb == null) continue;
        final low = thumb.toLowerCase();
        if (_reThumbExt.hasMatch(low) ||
            low.contains('thumb') ||
            low.contains('thumbnail') ||
            low.contains('cover') ||
            low.contains('poster') ||
            low.contains('preview') ||
            low.contains('image') ||
            low.contains('photo') ||
            low.contains('img')) {
          return thumb;
        }
      }
    }
    return null;
  }

  String? _extractDurationLabel(String html) {
    final raw = _durationSecondsFromText(html);
    if (raw != null && raw > 0) return _formatDurationLabel(raw);
    final attr = _reDurationAttr.firstMatch(html)?.group(1);
    if (attr != null) {
      final label = _normalizeDurationLabel(attr);
      if (label != null) return label;
    }
    final explicit = _reExplicitHms.firstMatch(html)?.group(1);
    if (explicit != null) return explicit;
    return null;
  }

  String? _extractDurationFromChunks(
    List<String> chunks,
    int chunkIndex,
    String chunk,
  ) {
    final candidates = <String>[
      chunk,
      if (chunkIndex + 1 < chunks.length) '$chunk${chunks[chunkIndex + 1]}',
      if (chunkIndex > 0) '${chunks[chunkIndex - 1]}$chunk',
      if (chunkIndex + 2 < chunks.length)
        '$chunk${chunks[chunkIndex + 1]}${chunks[chunkIndex + 2]}',
    ];
    for (final candidate in candidates) {
      final duration = _extractDurationLabel(candidate);
      if (duration != null) return duration;
    }
    return null;
  }

  String? _normalizeDurationLabel(String raw) {
    final seconds = _durationSecondsFromText(raw);
    if (seconds != null && seconds > 0) return _formatDurationLabel(seconds);
    final label = raw
        .replaceAll('&nbsp;', ' ')
        .replaceAll(_reWhitespace, ' ')
        .trim();
    if (_rePlainHms.hasMatch(label)) return label;
    return null;
  }

  int? _durationSecondsFromText(String raw) {
    final text = raw
        .replaceAll(r'\/', '/')
        .replaceAll('&amp;', '&')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(_reWhitespace, ' ')
        .toLowerCase()
        .trim();
    if (text.isEmpty) return null;
    // 前置短路：既无冒号（h:mm[:ss] 形态）也无时长词的文本不可能是时长，
    // 省 5 条正则与逐词回溯（对标题类短文本命中率高）。
    if (!text.contains(':') && !text.contains(_reDurationWord)) return null;

    final hms = _reDurHms.firstMatch(text);
    if (hms != null) {
      final hours = int.tryParse(hms.group(1) ?? '') ?? 0;
      final minutes = int.tryParse(hms.group(2) ?? '') ?? 0;
      final seconds = int.tryParse(hms.group(3) ?? '') ?? 0;
      return hours * 3600 + minutes * 60 + seconds;
    }

    final ms = _reDurMs.firstMatch(text);
    if (ms != null) {
      final minutes = int.tryParse(ms.group(1) ?? '') ?? 0;
      final seconds = int.tryParse(ms.group(2) ?? '') ?? 0;
      return minutes * 60 + seconds;
    }

    // (?!\s*(?:ago|前)):卡片里常见的发布时间"10 hours ago / 3 小时前"
    // 不是时长,必须拒收。
    final hMin = _reDurHoursMin.firstMatch(text);
    if (hMin != null) {
      final hours = double.tryParse(hMin.group(1) ?? '') ?? 0;
      final minutes = double.tryParse(hMin.group(2) ?? '') ?? 0;
      return (hours * 3600 + minutes * 60).round();
    }

    final minOnly = _reDurMinutesOnly.firstMatch(text);
    if (minOnly != null) {
      final minutes = double.tryParse(minOnly.group(1) ?? '') ?? 0;
      return (minutes * 60).round();
    }

    final secOnly = _reDurSecondsOnly.firstMatch(text);
    if (secOnly != null) {
      final seconds = double.tryParse(secOnly.group(1) ?? '') ?? 0;
      return seconds.round();
    }

    return null;
  }

  String _formatDurationLabel(int seconds) {
    final safe = seconds < 0 ? 0 : seconds;
    final hours = safe ~/ 3600;
    final minutes = (safe % 3600) ~/ 60;
    final secs = safe % 60;
    if (hours > 0) {
      return '${hours.toString()}:${minutes.toString().padLeft(2, '0')}:'
          '${secs.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString()}:${secs.toString().padLeft(2, '0')}';
  }

  List<StreamQuality> _extractStreams(String html, String base) {
    final streams = <StreamQuality>[];
    final seen = <String>{};

    void add(String? u, {int w = 0, int h = 0}) {
      if (u == null || u.isEmpty) return;
      var url = u
          .replaceAll(r'\/', '/')
          .replaceAll(r'\u002F', '/')
          .replaceAll(r'\u002f', '/')
          .replaceAll(r'\u003A', ':')
          .replaceAll(r'\u003a', ':')
          .replaceAll(r'\u0026', '&')
          .replaceAll('&amp;', '&')
          .trim();
      if (url.startsWith('//')) url = 'https:$url';
      if (!url.startsWith('http')) url = _abs(base, url);
      // Skip obvious non-media / short teasers
      final low = url.toLowerCase();
      // 例外：faphouse（fhgte 卡 301 落点）的正片路径是
      // .../long_trailers/{q}.mp4——字面含 "trailers" 但确实是主视频，
      // 不能被防预告片过滤误杀（曾导致 iXXX 货架 40% 卡"无可播放"）。
      final mediaPath = Uri.tryParse(url)?.path.toLowerCase() ?? '';
      // HTML embed metadata must fall through to the iframe resolver.
      if (mediaPath.endsWith('.html') || mediaPath.endsWith('.htm')) return;
      if (low.contains('.js') ||
          low.contains('.css') ||
          low.contains('favicon') ||
          _reImageExt.hasMatch(low) ||
          (low.contains('trailer') && !low.contains('long_trailers')) ||
          low.contains('/preview') ||
          low.contains('mediabook') ||
          _reTeaser9s.hasMatch(low)) {
        return;
      }
      if (!seen.add(url)) return;
      if (h <= 0) {
        final hm = _reHeightToken.firstMatch(url);
        if (hm != null) h = int.tryParse(hm.group(1)!) ?? 0;
      }
      if (h <= 0) {
        if (low.contains('.m3u8')) {
          h = 720;
        } else if (low.contains('.mp4')) {
          h = 480;
        } else {
          h = 720;
        }
      }
      if (w <= 0) w = (h * 16 / 9).round();
      streams.add(StreamQuality(width: w, height: h, url: url));
    }

    // HLS absolute
    for (final m in _reHlsAbs.allMatches(html)) {
      add(m.group(1)?.replaceAll(r'\/', '/'), h: 720);
    }
    // HLS relative / escaped
    for (final m in _reHlsRel.allMatches(html)) {
      final u = m.group(1);
      if (u != null && !u.startsWith('data:')) add(u, h: 720);
    }
    // Stop at either quote to avoid treating JS punctuation as a second URL.
    for (final m in _reHlsPacked.allMatches(html)) {
      add(m.group(1)?.replaceAll(r'\/', '/'), h: 720);
    }

    // mp4
    for (final m in _reMp4Quoted.allMatches(html)) {
      add(m.group(1), h: 480);
    }

    // og:video
    add(
      _metaContent(html, {'og:video', 'og:video:url', 'twitter:player:stream'}),
      h: 720,
    );

    for (final m in _reSourceSrc.allMatches(html)) {
      add(m.group(1), h: 480);
    }
    for (final m in _reVideoSrc.allMatches(html)) {
      add(m.group(1), h: 480);
    }

    // XVideos-style helpers
    final hls = _reXvHlsSingle.firstMatch(html) ?? _reXvHlsDouble.firstMatch(html);
    if (hls != null) add(hls.group(1), h: 720);
    final high = _reXvHigh.firstMatch(html);
    if (high != null) add(high.group(1), h: 480);
    final low = _reXvLow.firstMatch(html);
    if (low != null) add(low.group(1), h: 240);

    // JSON-LD / common keys
    for (final m in _reContentUrl.allMatches(html)) {
      add(m.group(1), h: 720);
    }
    for (final m in _reMediaKey.allMatches(html)) {
      add(m.group(1), h: 720);
    }
    for (final m in _reQualityMap.allMatches(html)) {
      final hh = int.tryParse(m.group(1)!) ?? 0;
      add(m.group(2), h: hh > 0 ? hh : 720);
    }

    // MacCMS / Chinese portals: accept direct media only. Parser endpoints are
    // resolved asynchronously by _resolveMacCmsPlayer.
    final blob = _macCmsPlayerBlob(html);
    if (blob != null) {
      final um = _reMacCmsUrlKey.firstMatch(blob);
      if (um != null) {
        final encrypt = int.tryParse(
              _reMacCmsEncrypt.firstMatch(blob)?.group(1) ?? '',
            ) ??
            0;
        final u = _decodeMacCmsUrl(um.group(1)!, encrypt);
        if (_looksLikeMediaUrl(u)) add(u, h: 720);
      }
    }
    final urlM = _reMacCmsDirectUrl.firstMatch(html);
    if (urlM != null) add(urlM.group(1), h: 720);

    return streams;
  }

  /// Broader second-pass for packed / unicode-escaped media URLs.
  List<StreamQuality> _extractStreamsLoose(String html, String base) {
    final decoded = html
        .replaceAll(r'\/', '/')
        .replaceAll(r'\u002F', '/')
        .replaceAll(r'\u002f', '/')
        .replaceAll(r'\u003A', ':')
        .replaceAll(r'\u003a', ':')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\x2F', '/')
        .replaceAll(r'\x2f', '/')
        .replaceAll('&quot;', '"')
        .replaceAll('&#34;', '"')
        .replaceAll('&#x22;', '"')
        .replaceAll('&amp;', '&');
    return _extractStreams(decoded, base);
  }

  Future<List<StreamQuality>> _extractLiveStreams(
    SiteDef site,
    String pageUrl,
    String html,
    String base,
  ) async {
    final streams = <StreamQuality>[];
    streams.addAll(_extractStreams(html, base));
    streams.addAll(_extractStreamsLoose(html, base));

    final room = _usernameFromUrl(pageUrl) ?? '';

    // Chaturbate: edge HLS + room Dossier API (live only, not VOD shows)
    if (site.isChaturbate) {
      for (final m in _reChaturbateEdgeHls.allMatches(html)) {
        var u = m.group(0)!.replaceAll(r'\/', '/');
        if (u.startsWith('//')) u = 'https:$u';
        // Skip non-live VOD / sex-show replays when possible
        final low = u.toLowerCase();
        if (low.contains('record') || low.contains('/vod/')) continue;
        streams.add(StreamQuality(width: 1280, height: 720, url: u));
      }
      final hlsSrc = _reHlsSourceField.firstMatch(html);
      if (hlsSrc != null) {
        var u = hlsSrc.group(1)!.replaceAll(r'\/', '/');
        if (u.startsWith('//')) u = 'https:$u';
        streams.add(StreamQuality(width: 1280, height: 720, url: u));
      }

      if (room.isNotEmpty) {
        // Set 保序去重:base 与 preferredBase 相同时第一条与第三条是同一个
        // URL,不去重会在失败路径上把 chatvideocontext 重抓一遍。
        final apis = <String>{
          '$base/api/chatvideocontext/$room/',
          '$base/$room/',
          '${_ranker.preferredBase(site)}/api/chatvideocontext/$room/',
        }.toList();
        for (final api in apis) {
          try {
            final raw = await _getHtml(
              api,
              headers: {
                ...AppHttpHeaders.forSite(base),
                'Referer': pageUrl,
                'Accept': 'application/json,text/html,*/*',
                'X-Requested-With': 'XMLHttpRequest',
              },
            );
            for (final m in _reAnyEdgeHls.allMatches(raw)) {
              var u = m.group(0)!.replaceAll(r'\/', '/');
              streams.add(StreamQuality(width: 1280, height: 720, url: u));
            }
            final hs = _reHlsSourceField.firstMatch(raw);
            if (hs != null) {
              var u = hs.group(1)!.replaceAll(r'\/', '/');
              if (u.startsWith('//')) u = 'https:$u';
              streams.add(StreamQuality(width: 1280, height: 720, url: u));
            }
            if (streams.isNotEmpty) break;
          } catch (e) {
            if (e is DioException && CancelToken.isCancel(e)) rethrow;
          }
        }
      }
    }

    // Stripchat / xHamsterLive: doppiocdn HLS by model username
    if (site.isStripchat) {
      // Stripchat embeds 20-second previews beside its live metadata. Keep
      // only the room stream name and derive the rolling live master URL.
      streams.clear();

      void addStripchatStream(String rawValue) {
        final value = rawValue.replaceAll(r'\/', '/');
        final embeddedName = _reStripchatHlsName.firstMatch(value)?.group(1);
        final name = embeddedName ?? value;
        if (!_reStripchatRoomName.hasMatch(name)) return;
        streams.add(
          StreamQuality(
            width: 1280,
            height: 720,
            url:
                'https://edge-hls.doppiocdn.com/hls/$name/master/${name}_auto.m3u8',
          ),
        );
      }

      for (final m in _reStripchatPageHls.allMatches(html)) {
        addStripchatStream(m.group(0)!);
      }
      // streamName in initial state
      final sn = _reStripchatStreamName.firstMatch(html);
      if (sn != null) {
        addStripchatStream(sn.group(1)!);
      }

      // model view API
      if (room.isNotEmpty) {
        try {
          final raw = await _getHtml(
            '$base/api/front/v2/models/username/$room/cam',
            headers: {
              ...AppHttpHeaders.forSite(base),
              'Accept': 'application/json',
              'Referer': pageUrl,
            },
          );
          for (final m in _reAnyEdgeHls.allMatches(raw)) {
            addStripchatStream(m.group(0)!);
          }
          final apiField = _reStripchatStreamName.firstMatch(raw);
          if (apiField != null) {
            addStripchatStream(apiField.group(1)!);
          }
        } catch (e) {
          if (e is DioException && CancelToken.isCancel(e)) rethrow;
        }
      }
    }

    // Dedup + drop obvious non-live VOD if live candidates exist
    final seen = <String>{};
    final live = <StreamQuality>[];
    final other = <StreamQuality>[];
    for (final s in streams) {
      if (!seen.add(s.url)) continue;
      final low = s.url.toLowerCase();
      if (low.contains('.m3u8') &&
          !low.contains('/vod/') &&
          !low.contains('record')) {
        live.add(s);
      } else {
        other.add(s);
      }
    }
    return live.isNotEmpty ? live : other;
  }
}

enum MirrorFailureKind {
  dns,
  timeout,
  forbidden,
  blocked,
  structureChanged,
  network,
  cancelled,
}

class MirrorHealth {
  const MirrorHealth({
    required this.url,
    required this.checkedAt,
    required this.latency,
    this.failure,
    this.detail,
  });

  final String url;
  final DateTime checkedAt;
  final Duration latency;
  final MirrorFailureKind? failure;
  final String? detail;

  bool get isAvailable => failure == null;
}

class _MirrorProbe {
  const _MirrorProbe({required this.index, this.page, this.error});

  final int index;
  final _FetchedPage? page;
  final Object? error;
}

class _FetchedPage {
  const _FetchedPage({
    required this.html,
    required this.url,
    required this.base,
  });

  final String html;
  final String url;
  final String base;
}
