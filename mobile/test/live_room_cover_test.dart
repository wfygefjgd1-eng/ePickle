import 'package:epickle/widgets/stripchat_live_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = 'epickle/stripchat_live_control';
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  Future<void> signal(String method, Object arguments) async {
    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      channel,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      null,
    );
  }

  setUp(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method == 'create') return 17;
      if (call.method == 'resize') {
        return {
          'width': call.arguments['width'],
          'height': call.arguments['height'],
        };
      }
      return null;
    });
  });

  testWidgets(
    'room cover stays quiet for short starts and ignores stale ready/skip/failure',
    (t) async {
      final playing = <String>[];
      final failures = <String>[];
      Future<int> open(String name) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StripchatLiveView(
                roomUrl: 'https://fixture.test/$name',
                muted: true,
                onPlaying: () => playing.add(name),
                onFailure: failures.add,
              ),
            ),
          ),
        );
        await t.pump();
        final params =
            t.widget<AndroidView>(find.byType(AndroidView)).creationParams
                as Map;
        return params['playbackId'] as int;
      }

      final first = await open('first');
      await t.pump(const Duration(seconds: 2));
      expect(find.byType(LiveRoomCover), findsOneWidget);
      expect(find.textContaining('正在连接'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      final second = await open('second');
      expect(first, isNot(second));
      await signal('onVideoPlaying', first);
      await signal('skip', first);
      await signal('onLiveFailed', {'id': first, 'message': 'stale'});
      await t.pump();
      expect(playing, isEmpty);
      expect(failures, isEmpty);
      await t.pump(const Duration(milliseconds: 2600));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await signal('onVideoPlaying', second);
      await signal('onVideoPlaying', second);
      await signal('skip', second);
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(playing, ['second']);
      expect(failures, isEmpty);
      expect(find.byType(LiveRoomCover), findsNothing);
      expect(find.byType(AndroidView), findsOneWidget);
      await signal('onLiveFailed', {'id': second, 'message': '断流'});
      await signal('onLiveFailed', {'id': second, 'message': '重复断流'});
      await signal('onVideoPlaying', second);
      await t.pump();
      await t.pump(const Duration(seconds: 3));
      expect(playing, ['second']);
      expect(failures, ['断流']);
      expect(find.byType(LiveRoomCover), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      failures.clear();
      final third = await open('third');
      expect(find.byType(LiveRoomCover), findsOneWidget);
      await signal('onLiveFailed', {'id': third, 'message': '下播'});
      expect(failures, ['下播']);
      final last = await open('last');
      await signal('skip', last);
      expect(failures, ['下播', '直播连接超时']);
      await t.pumpWidget(const SizedBox.shrink());
      await signal('onVideoPlaying', last);
      expect(playing, ['second']);
    },
  );

  testWidgets(
    'a web fallback records only a real video start without a live poster',
    (t) async {
      var count = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StripchatLiveView(
              roomUrl: 'https://fixture.test/movie',
              muted: false,
              stripchatMode: false,
              onPlaying: () => count++,
            ),
          ),
        ),
      );
      await t.pump();
      final args =
          t.widget<AndroidView>(find.byType(AndroidView)).creationParams as Map;
      expect(find.byType(LiveRoomCover), findsNothing);
      expect(count, 0);
      await signal('onVideoPlaying', args['playbackId']);
      await t.pump();
      expect(count, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
