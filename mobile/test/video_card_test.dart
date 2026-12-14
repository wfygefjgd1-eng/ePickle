import 'dart:async';

import 'package:epickle/models/video_item.dart';
import 'package:epickle/widgets/video_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('live cards show a single native badge for LIVE duration', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoCard(
            item: const VideoItem(
              url: 'https://fixture.test/live',
              title: '直播间',
              duration: 'LIVE',
            ),
            live: true,
            onTap: () {},
          ),
        ),
      ),
    );
    expect(find.text('直播'), findsOneWidget);
    expect(find.text('LIVE'), findsNothing);
  });

  testWidgets('Ignores a stale lookup when the same URL is reused', (
    tester,
  ) async {
    const first = VideoItem(url: 'https://example.com/a', title: 'A');
    const second = VideoItem(url: 'https://example.com/b', title: 'B');
    final requests = <Completer<String?>>[];

    Future<String?> resolve(VideoItem item) {
      final request = Completer<String?>();
      requests.add(request);
      return request.future;
    }

    Future<void> show(VideoItem item) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoCard(item: item, onTap: () {}, resolveDuration: resolve),
        ),
      ),
    );

    await show(first);
    await show(second);
    await show(first);
    expect(requests, hasLength(3));

    requests[2].complete('3:00');
    requests[1].complete('2:00');
    await tester.pumpAndSettle();
    expect(find.text('3:00'), findsOneWidget);

    requests[0].complete('1:00');
    await tester.pumpAndSettle();
    expect(find.text('3:00'), findsOneWidget);
    expect(find.text('1:00'), findsNothing);
  });

  testWidgets('Keeps a supplied duration when a pending lookup completes', (
    tester,
  ) async {
    const item = VideoItem(url: 'https://example.com/a', title: 'A');
    final request = Completer<String?>();
    Future<String?> resolve(VideoItem item) => request.future;

    Future<void> show(VideoItem item) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoCard(item: item, onTap: () {}, resolveDuration: resolve),
        ),
      ),
    );

    await show(item);
    await show(item.copyWith(duration: '4:00'));
    request.complete('1:00');
    await tester.pumpAndSettle();

    expect(find.text('4:00'), findsOneWidget);
    expect(find.text('1:00'), findsNothing);
  });
}
