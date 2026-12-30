import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:epickle/models/video_item.dart';
import 'package:epickle/services/generic_site_api.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/services/phub_api.dart';
import 'package:epickle/services/xvideos_api.dart';
import 'package:epickle/services/huangguo_api.dart';
import 'package:epickle/utils/http_client.dart';
import 'package:epickle/utils/http_headers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  final enabled = Platform.environment['LIVE_SOURCE_TEST'] == '1';
  // Flutter's widget binding otherwise replaces all real HTTP with status 400.
  if (enabled) HttpOverrides.global = null;

  test('every visible source has valid, distinct navigation tags', () {
    expect(
      SourceCatalog.all.map((site) => site.id).toSet().length,
      SourceCatalog.all.length,
    );
    for (final site in SourceCatalog.all) {
      expect(site.tags, isNotEmpty, reason: site.id);
      expect(site.directoryTags, isNotEmpty, reason: site.id);
      for (final tags in [site.tags, site.directoryTags]) {
        expect(
          tags.map((tag) => tag.id).toSet().length,
          tags.length,
          reason: site.id,
        );
        for (final tag in tags) {
          expect(tag.id.trim(), isNotEmpty, reason: site.id);
          expect(tag.label.trim(), isNotEmpty, reason: site.id);
        }
      }
    }
  });

  test(
    'live source diagnostic reaches final media playlists',
    () async {
      final requested =
          (Platform.environment['LIVE_SITE_IDS'] ??
                  SourceCatalog.all.map((site) => site.id).join(','))
              .split(',')
              .map((value) => value.trim())
              .where((value) => value.isNotEmpty);
      final api = GenericSiteApi();
      final failures = <String>[];
      for (final id in requested) {
        try {
          final site = SourceCatalog.byId(id);
          if (site == null) throw StateError('unknown source');
          final feed = await switch (id) {
            'pornhub' => PhubApi().fetchRecommend(limit: 3, maxUrls: 1),
            'xvideos' => XvideosApi().fetchFeed(limit: 3, maxUrls: 1),
            'huangguo' => HuangGuoApi().fetchFeed(limit: 3),
            _ => api.fetchFeed(site, tagId: site.tags.first.id, limit: 3),
          };
          if (feed.isEmpty) throw StateError('empty feed');
          // ignore: avoid_print
          print('$id feed OK (${feed.length} cards)');
          if (site.isStripchat) {
            // WebRTC needs native player verification, beyond this HTTP test.
            // ignore: avoid_print
            print('stripchat ROOM LIST ONLY: native verification required');
            continue;
          }
          final detail = await switch (id) {
            'pornhub' => PhubApi().getVideoDetail(feed.first.url),
            'xvideos' => XvideosApi().getVideoDetail(feed.first.url),
            'huangguo' => HuangGuoApi().getVideoDetail(feed.first.url),
            _ => api.getVideoDetail(site, feed.first.url),
          };
          if (detail.streams.isEmpty) throw StateError('no media address');
          // ignore: avoid_print
          print('$id media candidates: ${detail.streams.length}');
          final mediaErrors = <String>[];
          StreamQuality? playable;
          for (final stream in detail.streams) {
            try {
              await _probeMedia(stream, detail.url);
              playable = stream;
              break;
            } catch (error) {
              mediaErrors.add(_diagnostic(error));
            }
          }
          if (playable == null) {
            failures.add('$id media: ${mediaErrors.toSet().join(', ')}');
            continue;
          }
          // Useful when this opt-in test is run manually during source repairs.
          // ignore: avoid_print
          print('$id OK (${playable.url.contains('.m3u8') ? 'HLS' : 'file'})');
        } catch (error) {
          failures.add('$id: ${_diagnostic(error)}');
          // ignore: avoid_print
          print('$id FAILED: ${_diagnostic(error)}');
        }
      }
      expect(failures, isEmpty, reason: failures.join('\n'));
    },
    skip: enabled ? false : 'set LIVE_SOURCE_TEST=1 to probe external sites',
    timeout: const Timeout(Duration(minutes: 15)),
  );
}

Future<void> _probeMedia(
  StreamQuality stream,
  String pageUrl, {
  int depth = 0,
}) async {
  if (depth > 4) throw StateError('HLS playlist nesting exceeds four levels');
  final dio = AppHttpClient.create(
    headers: {
      ...AppHttpHeaders.forMediaUrl(
        stream.url,
        pageUrl: stream.referer ?? pageUrl,
      ),
      ...stream.headers,
    },
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 15),
  );
  try {
    final uri = Uri.parse(stream.url);
    if (!uri.path.toLowerCase().contains('.m3u8')) {
      return await _probePrefix(dio, stream.url);
    }
    final response = await dio.get<ResponseBody>(
      stream.url,
      options: Options(responseType: ResponseType.stream),
    );
    if (response.statusCode != 200 || response.data == null) {
      throw StateError('HTTP ${response.statusCode}');
    }
    final buf = BytesBuilder(copy: false);
    await for (final chunk in response.data!.stream) {
      if (buf.length + chunk.length > 2 * 1024 * 1024) {
        throw StateError('oversize playlist');
      }
      buf.add(chunk);
    }
    final body = utf8.decode(buf.takeBytes(), allowMalformed: true);
    if (!body.trimLeft().startsWith('#EXTM3U')) {
      throw StateError('invalid playlist');
    }
    final variant = body
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .firstWhere(
          (line) => line.isNotEmpty && !line.startsWith('#'),
          orElse: () => '',
        );
    if (variant.isEmpty) throw StateError('empty playlist');
    final next = response.realUri.resolve(variant);
    if (body.contains('#EXTINF')) {
      return await _probePrefix(dio, next.toString());
    }
    await _probeMedia(
      StreamQuality(
        width: stream.width,
        height: stream.height,
        url: next.toString(),
        referer: stream.referer,
        headers: stream.headers,
      ),
      pageUrl,
      depth: depth + 1,
    );
  } finally {
    dio.close(force: true);
  }
}

// Some CDNs return the entire video even for a 2 KiB Range. Stop the stream
// as soon as the first data arrives, keeping credentials and URLs out of logs.
Future<void> _probePrefix(Dio dio, String url) async {
  final response = await dio.get<ResponseBody>(
    url,
    options: Options(
      responseType: ResponseType.stream,
      headers: {'Range': 'bytes=0-2047'},
    ),
  );
  final code = response.statusCode;
  if ((code != 200 && code != 206) || response.data == null) {
    throw StateError('HTTP $code');
  }
  final type = response.headers.value('content-type')?.toLowerCase() ?? '';
  final bytes = await response.data!.stream.firstWhere(
    (data) => data.isNotEmpty,
  );
  final prefix = utf8
      .decode(bytes.take(96).toList(), allowMalformed: true)
      .trimLeft()
      .toLowerCase();
  if (type.contains('text/html') ||
      type.contains('application/json') ||
      prefix.startsWith('<html') ||
      prefix.startsWith('<!doctype') ||
      prefix.startsWith('{"') ||
      prefix.startsWith('#extm3u')) {
    throw StateError('not media data');
  }
}

String _diagnostic(Object error) {
  if (error is DioException) {
    return '${error.type.name} ${error.response?.statusCode ?? ''}'.trim();
  }
  final text = error.toString();
  if (text.contains('年龄验证')) return 'age verification';
  if (text.contains('受限首页')) return 'restricted home';
  if (text.contains('403')) return 'access denied';
  if (error is StateError &&
      RegExp(
        r'^(HTTP \d{3}|invalid playlist|empty playlist|oversize playlist|not media data|no media address|empty feed)$',
      ).hasMatch(error.message)) {
    return error.message;
  }
  return error.runtimeType.toString();
}
