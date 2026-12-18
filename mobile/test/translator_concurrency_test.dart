import 'dart:async';

import 'package:dio/dio.dart';
import 'package:epickle/services/translator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a stale page stops scheduling titles and preserves unstarted text', () async {
    SharedPreferences.setMockInitialValues({});
    final dio = Dio();
    var current = true;
    var calls = 0;
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      calls++;
      current = false;
      handler.resolve(Response(requestOptions: options, data: [
        [
          ['译文']
        ]
      ]));
    }));
    final input = List.generate(40, (index) => 'title $index');
    final result = await Translator(dio: dio).batchEnToZh(
      input,
      isCurrent: () => current,
    );
    expect(calls, inInclusiveRange(1, 5));
    expect(result.skip(5), input.skip(5));
    dio.close();
  });

  test('overlapping callers share requests and a slow title leaves four lanes available', () async {
    SharedPreferences.setMockInitialValues({});
    final dio = Dio();
    final titles = <String>[];
    final releaseFirst = Completer<void>();
    final reachedSixth = Completer<void>();
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
      final title = options.uri.queryParameters['q']!;
      titles.add(title);
      if (title == 'one') await releaseFirst.future;
      if (title == 'six') reachedSixth.complete();
      handler.resolve(Response(requestOptions: options, data: [
        [
          ['译$title']
        ]
      ]));
    }));
    final translator = Translator(dio: dio);
    final input = ['one', 'two', 'three', 'four', 'five', 'six'];
    final batch = translator.batchEnToZh(input);
    final single = translator.enToZh('one');
    try {
      await reachedSixth.future.timeout(const Duration(seconds: 5));
    } finally {
      releaseFirst.complete();
    }
    expect(await single, '译one');
    expect(await batch, input.map((title) => '译$title').toList());
    expect(titles, unorderedEquals(input));
    dio.close();
  });

  test(
    'saved title translation skips queued stale rows and accepts Japanese kanji with kana',
    () async {
      SharedPreferences.setMockInitialValues({});
      final dio = Dio();
      final requests = <String>[];
      final release = Completer<void>();
      final firstWave = Completer<void>();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            requests.add(options.uri.queryParameters['q']!);
            if (requests.length == 5) firstWave.complete();
            await release.future;
            handler.resolve(
              Response(
                requestOptions: options,
                data: [
                  [
                    ['译文'],
                  ],
                ],
              ),
            );
          },
        ),
      );
      final translator = Translator(dio: dio);
      var current = true;
      final jobs = Future.wait([
        for (final name in [
          '東京での朝ごはん',
          'second',
          'third',
          'fourth',
          'fifth',
          'gone',
          '跳过中文',
          'https://example.test',
        ])
          translator.savedTitleToZh(name, isCurrent: () => current),
      ]);
      try {
        await firstWave.future.timeout(const Duration(seconds: 5));
        expect(requests, hasLength(5));
        current = false;
      } finally {
        release.complete();
      }
      final result = await jobs;
      expect(result.take(5), everyElement('译文'));
      expect(result.skip(5), ['gone', '跳过中文', 'https://example.test']);
      expect(requests, hasLength(5));
      await translator.stopForWipe();
      dio.close();
    },
  );

  testWidgets(
    'privacy reset cancels translation cache writes and refuses late title requests',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      final dio = Dio();
      var calls = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            handler.resolve(
              Response(
                requestOptions: options,
                data: [
                  [
                    ['中文标题'],
                  ],
                ],
              ),
            );
          },
        ),
      );
      final translator = Translator(dio: dio);
      final pending = translator.enToZh('test');
      await t.pump(const Duration(milliseconds: 20));
      expect(await pending, '中文标题');
      await translator.stopForWipe();
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
      expect(await translator.enToZh('late'), 'late');
      await t.pump(const Duration(seconds: 2));
      expect(calls, 1);
      expect(prefs.getKeys(), isEmpty);
      dio.close();
    },
  );
}
