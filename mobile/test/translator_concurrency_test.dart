import 'dart:async';

import 'package:dio/dio.dart';
import 'package:epickle/services/translator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
}
