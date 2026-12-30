import 'dart:async';

import 'package:flutter/material.dart';
import 'package:epickle/widgets/launch_reset_card.dart';
import 'package:epickle/services/launch_reset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;
  setUp(() {
    calls = [];
    SharedPreferences.setMockInitialValues({
      'playback_muted': true,
      'recent': ['test'],
    });
    messenger.setMockMethodCallHandler(LaunchReset.channel, (call) async {
      calls.add(call.method);
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(LaunchReset.channel, null));
  test('fresh install defaults to resetting before stores load', () async {
    expect(await LaunchReset.prepare(), isTrue);
    expect(calls, ['resetOnLaunch']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('recent'), isFalse);
    expect(prefs.containsKey('playback_muted'), isFalse);
    expect(await LaunchReset.prepare(), isTrue);
  });
  test('turning off survives launch and avoids the native wipe', () async {
    await LaunchReset.save(false);
    expect(await LaunchReset.prepare(), isFalse);
    expect(calls, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('recent'), ['test']);
    await LaunchReset.save(true);
    expect(prefs.getStringList('recent'), ['test']);
    expect(await LaunchReset.prepare(), isTrue);
    expect(calls, ['resetOnLaunch']);
  });
  test('native reset failure is not reported as success', () async {
    messenger.setMockMethodCallHandler(
      LaunchReset.channel,
      (call) async => throw PlatformException(code: 'reset_failed'),
    );
    await expectLater(LaunchReset.prepare(), throwsA(isA<PlatformException>()));
  });

  test('joined resets share one pending deletion even after timeout', () async {
    final gate = Completer<void>();
    final started = Completer<void>();
    messenger.setMockMethodCallHandler(LaunchReset.channel, (call) async {
      calls.add(call.method);
      if (!started.isCompleted) started.complete();
      await gate.future;
      return null;
    });
    final slow = LaunchReset.prepare(timeout: Duration.zero);
    await expectLater(slow, throwsA(isA<TimeoutException>()));
    await started.future;
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('recent'), isTrue);
    final first = LaunchReset.prepare();
    final second = LaunchReset.prepare();
    gate.complete();
    expect(await Future.wait([first, second]), [true, true]);
    expect(calls, ['resetOnLaunch']);
    expect(prefs.containsKey('recent'), isFalse);
  });

  test('an unreadable reset option cannot silently erase user data', () async {
    SharedPreferences.setMockInitialValues({LaunchReset.key: 'invalid'});
    await expectLater(LaunchReset.prepare(), throwsStateError);
    expect(calls, isEmpty);
    await LaunchReset.save(false);
    expect(await LaunchReset.prepare(), isFalse);
    expect(calls, isEmpty);
  });

  testWidgets('reset control fits a narrow screen and does not wipe on tap', (
    tester,
  ) async {
    LaunchReset.enabled.value = true;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SizedBox(width: 288, child: LaunchResetCard())),
      ),
    );
    await tester.tap(find.text('查看重置范围'));
    await tester.pumpAndSettle();
    expect(find.text('知道了'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('冷启动自动重置'));
    await tester.pumpAndSettle();
    expect(LaunchReset.enabled.value, isFalse);
    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
