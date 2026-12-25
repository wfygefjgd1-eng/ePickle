import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:epickle/services/site_tag_feed.dart';
import 'package:epickle/services/source_catalog.dart';
import 'package:epickle/utils/http_client.dart';
import 'package:epickle/utils/http_headers.dart';

final _duration = RegExp(
  r'^(?:\d+(?::\d{2}){1,2}|\d+\s*(?:sec|min)|\d+\s*h(?:\s*\d+\s*min)?)$',
  caseSensitive: false,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  test(
    'directory duration counts include second and hour labels, excluding live and dates',
    () {
      for (final value in [
        '01:59',
        '1:02:35',
        '69 sec',
        '9 min',
        '1 h 51 min',
      ]) {
        expect(_duration.hasMatch(value), isTrue, reason: value);
      }
      for (final value in ['-', 'LIVE', '发布 10-12', '2026-12-13']) {
        expect(_duration.hasMatch(value), isFalse, reason: value);
      }
    },
  );
  final enabled = Platform.environment['DIRECTORY_AUDIT'] == '1';
  if (enabled) {
    HttpOverrides.global = null;
    final proxy = Uri.tryParse(Platform.environment['HTTPS_PROXY'] ?? '');
    if (proxy != null && proxy.scheme == 'http' && proxy.host.isNotEmpty) {
      AppHttpClient.applyProxyConfig(
        enabled: true,
        host: proxy.host,
        port: proxy.port,
        type: 'http',
      );
    }
  }
  test(
    'audit every category through the same loader as the directory',
    () async {
      final output = Directory('../_scratchaudit')..createSync(recursive: true);
      final prefix =
          Platform.environment['DIRECTORY_REPORT_PREFIX'] ?? 'directory';
      final report = File('${output.path}/$prefix-audit.jsonl');
      // Only re-probe empty/error pairs from a prior JSONL report when set.
      // Keep the input and its upstream inventory intact.
      final retryPath = Platform.environment['DIRECTORY_RETRY_FROM'];
      final retry = <(String, String)>{};
      if (retryPath != null) {
        final input = File(retryPath);
        if (report.existsSync() &&
            FileSystemEntity.identicalSync(input.path, report.path)) {
          fail('Use a distinct DIRECTORY_REPORT_PREFIX for retry results');
        }
        for (final line in input.readAsLinesSync()) {
          final row = jsonDecode(line) as Map<String, dynamic>;
          if (row['status'] == 'empty' || row['status'] == 'error') {
            retry.add((row['site'] as String, row['tag'] as String));
          }
        }
      }
      report.writeAsStringSync('');
      final inventory = File('${output.path}/$prefix-upstream.jsonl');
      if (retryPath == null) inventory.writeAsStringSync('');
      final selected = (Platform.environment['DIRECTORY_SITE_IDS'] ?? '')
          .split(',')
          .where((id) => id.isNotEmpty)
          .toSet();
      final sites = SourceCatalog.all.where(
        (site) => selected.isEmpty || selected.contains(site.id),
      );
      final queues = <List<Future<void> Function()>>[];
      for (final site in sites) {
        final jobs = <Future<void> Function()>[];
        queues.add(jobs);
        final api = SiteTagFeed();
        for (final tag in site.directoryTags) {
          if (retryPath != null && !retry.contains((site.id, tag.id))) continue;
          jobs.add(() async {
            final result = <String, Object?>{
              'site': site.id,
              'tag': tag.id,
              'label': tag.label,
              'checkedAt': DateTime.now().toUtc().toIso8601String(),
            };
            try {
              final items = await api.fetch(
                site,
                tag,
                page: 1,
                exclude: const {},
              );
              result['status'] = items.isEmpty ? 'empty' : 'ok';
              result['count'] = items.length;
              result['titles'] = items
                  .where((v) => v.title.trim().isNotEmpty)
                  .length;
              result['thumbnails'] = items
                  .where((v) => v.thumb?.isNotEmpty == true)
                  .length;
              result['durations'] = items
                  .where((v) => _duration.hasMatch(v.duration.trim()))
                  .length;
              result['unique'] = items.map((v) => v.viewkey).toSet().length;
              if (items.isNotEmpty) {
                result['sample'] = items.first.url;
                result['thumbnail'] = items.first.thumb;
                result['durationSample'] = items.first.duration;
              }
            } catch (error) {
              result['status'] = 'error';
              result['error'] = error.toString();
            }
            report.writeAsStringSync(
              '${jsonEncode(result)}\n',
              mode: FileMode.append,
            );
            // ignore: avoid_print
            print('${site.id} ${tag.id}: ${result['status']}');
          });
        }
        if (retryPath != null) continue;
        jobs.add(() async {
          final paths = switch (site.id) {
            'pornhub' => ['/categories'],
            'xvideos' => ['/tags'],
            'xnxx' => ['/tags'],
            'xhamster' => ['/categories'],
            'redtube' => ['/categories'],
            'eporner' => ['/categories/'],
            'tnaflix' => ['/categories'],
            'qinav' => ['/tags.html', '/category/1.html'],
            'ro85' => ['/tags/'],
            'stripchat' => ['/tags'],
            _ => ['/'],
          };
          final dio = AppHttpClient.create(
            headers: AppHttpHeaders.forSite(site.primaryHost),
          );
          for (final path in paths) {
            final url = '${site.primaryHost}$path';
            final result = <String, Object?>{'site': site.id, 'url': url};
            try {
              final response = await dio.get<String>(
                url,
                options: Options(responseType: ResponseType.plain),
              );
              result['status'] = response.statusCode;
              final document = html.parse(response.data ?? '');
              result['title'] = document.querySelector('title')?.text;
              result['links'] = document
                  .querySelectorAll('a[href]')
                  .map(
                    (a) => {
                      'text': a.text.trim(),
                      'href': a.attributes['href'],
                    },
                  )
                  .where(
                    (a) =>
                        (a['text'] ?? '').isNotEmpty &&
                        (a['text'] ?? '').length < 70,
                  )
                  .toList();
            } catch (error) {
              result['error'] = error.toString();
            }
            inventory.writeAsStringSync(
              '${jsonEncode(result)}\n',
              mode: FileMode.append,
            );
          }
          dio.close(force: true);
        });
      }
      // Limit concurrent parsers so large pages from multiple sites do not
      // cause unrelated requests to time out on slower machines.
      final pending = queues.iterator;
      Future<void> worker() async {
        while (pending.moveNext()) {
          final jobs = pending.current;
          for (final (index, job) in jobs.indexed) {
            if (retryPath != null && index > 0) {
              await Future<void>.delayed(const Duration(seconds: 4));
            }
            await job();
          }
        }
      }

      await Future.wait(List.generate(3, (_) => worker()));
      final rows = report
          .readAsLinesSync()
          .map((line) => jsonDecode(line) as Map)
          .toList();
      if (retryPath != null) {
        expect(
          rows,
          isNotEmpty,
          reason:
              'No failed categories matched the current catalog and site selection',
        );
      }
      final failures = rows.where((row) => row['status'] != 'ok').toList();
      // ignore: avoid_print
      print(
        'CATEGORY AUDIT: ${rows.length} checked, ${failures.length} unsuccessful; ${report.path}',
      );
      expect(failures, isEmpty, reason: jsonEncode(failures));
    },
    skip: enabled
        ? false
        : 'set DIRECTORY_AUDIT=1 to probe category directories',
    timeout: const Timeout(Duration(minutes: 40)),
  );
}
