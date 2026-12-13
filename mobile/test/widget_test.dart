import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:epickle/app_player.dart';
import 'package:epickle/services/app_settings.dart';
import 'package:epickle/services/layout_settings.dart';
import 'package:epickle/services/watch_history.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('appearance defaults to blue and remembers the classic theme', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings();
    await settings.load();
    expect(settings.classicTheme, isFalse);
    await settings.setClassicTheme(true);
    final restored = AppSettings();
    await restored.load();
    expect(restored.classicTheme, isTrue);
  });

  testWidgets('Player app builds', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettings();
    final layout = LayoutSettings();
    final history = WatchHistory();
    await tester.pumpWidget(
      PlayerApp(settings: settings, layout: layout, history: history),
    );
    await tester.pump();
    expect(find.byType(MaterialApp), findsOneWidget);
    final app = find.byType(MaterialApp);
    expect(
      tester.widget<MaterialApp>(app).theme!.colorScheme.primary,
      const Color(0xFF409CFF),
    );
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('经典橙'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(app).theme!.colorScheme.primary,
      const Color(0xFFFF6B35),
    );
    // Let the mirror ranking debounce finish after home prefetch stops.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('Home search field stays above the iOS keyboard', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 932);
    tester.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      PlayerApp(
        settings: AppSettings(),
        layout: LayoutSettings(),
        history: WatchHistory(),
      ),
    );
    await tester.pumpAndSettle();

    final searchField = find.byType(TextField).first;
    final searchBar = find.byKey(const ValueKey('home_search_bar'));
    expect(tester.getBottomRight(searchField).dy, lessThan(220));
    expect(tester.getSize(searchBar).height, lessThan(70));
    expect(find.textContaining('ePickle'), findsOneWidget);
  });
}
