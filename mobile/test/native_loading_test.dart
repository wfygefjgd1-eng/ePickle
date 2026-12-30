import 'dart:async';

import 'package:epickle/utils/native_browser_http.dart';
import 'package:epickle/utils/request_scope.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('epickle/browser_http');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  const url = 'https://example.invalid/page';
  setUp(calls.clear);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Future<NativeBrowserHttpResponse?> render({int ms = 8000}) =>
      NativeBrowserHttp.render(
        url,
        headers: const {},
        timeout: Duration(milliseconds: ms),
      );

  testWidgets(
    'render queue expires, skips closed routes and reuses both slots',
    (t) async {
      final hold = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        await hold.future;
        return {'statusCode': 200, 'body': 'ready'};
      });
      final first = render();
      final second = render();
      final expired = render(ms: 80);
      final scope = RequestScope();
      final cancelled = scope.run(render);
      final last = render();
      await t.pump();
      expect(calls, hasLength(2));
      scope.cancel();
      await t.pump(const Duration(milliseconds: 81));
      expect(await expired, isNull);
      hold.complete();
      await t.pump();
      expect(await cancelled, isNull);
      expect((await first)?.statusCode, 200);
      expect((await second)?.statusCode, 200);
      expect((await last)?.body, 'ready');
      expect(calls, hasLength(3));
      await Future.wait([render(), render()]);
      expect(calls, hasLength(5));
    },
  );

  testWidgets('a stalled native callback cannot block following reads', (
    t,
  ) async {
    final pending = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      await pending.future;
      return null;
    });
    const timeout = Duration(milliseconds: 100);
    final page = NativeBrowserHttp.get(
      url,
      headers: const {},
      timeout: timeout,
    );
    final image = NativeBrowserHttp.getBytes(
      url,
      headers: const {},
      timeout: timeout,
    );
    final view = render(ms: 100);
    await t.pump();
    await t.pump(const Duration(seconds: 3));
    expect(await page, isNull);
    expect(await image, isNull);
    expect(await view, isNull);
    expect(calls, hasLength(3));
    pending.complete();
    await t.pump();
    expect(t.takeException(), isNull);
  });

  testWidgets('abandoned requests cannot start another native fallback', (
    t,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    final scope = RequestScope()..cancel();
    await scope.run(() async {
      const timeout = Duration(seconds: 1);
      expect(await render(), isNull);
      expect(
        await NativeBrowserHttp.get(url, headers: const {}, timeout: timeout),
        isNull,
      );
      expect(
        await NativeBrowserHttp.getBytes(
          url,
          headers: const {},
          timeout: timeout,
        ),
        isNull,
      );
    });
    expect(calls, isEmpty);
  });
}
