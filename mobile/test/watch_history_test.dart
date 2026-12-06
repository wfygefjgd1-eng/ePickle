import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:epickle/models/video_item.dart';
import 'package:epickle/services/watch_history.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('first-use reads once and persists concurrent changes in order', () async {
    final dir = await Directory.systemTemp.createTemp('epickle-history-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/watch_history_v1.json');
    await file.writeAsString('[{"url":"old","title":"Original"}]');
    final directory = Completer<Directory>();
    var lookups = 0;
    final history = WatchHistory(supportDirectory: () {
      lookups++;
      return directory.future;
    });
    const first = VideoItem(url: 'series', episode: 1, title: 'One');
    const second = VideoItem(url: 'series', episode: 2, title: 'Two');
    final writes = [history.record(first), history.record(second)];
    expect(lookups, 1);
    directory.complete(dir);
    await Future.wait(writes);
    List<dynamic> entries() => jsonDecode(file.readAsStringSync()) as List;
    expect(entries().map((e) => e['title']), ['Two', 'One', 'Original']);

    await Future.wait([history.record(first), history.clear(), history.record(second)]);
    expect(entries().map((e) => e['title']), ['Two']);
    await Future.wait([history.clear(), history.clear()]);
    expect(entries(), isEmpty);
    expect(lookups, 1);
    expect(await dir.list().length, 1);
  });
}
