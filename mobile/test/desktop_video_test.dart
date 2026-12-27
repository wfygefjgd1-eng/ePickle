import 'package:epickle/widgets/playback_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'desktop rotation leaves the control upright and resets per clip',
    (tester) async {
      Widget clip(int id) => MaterialApp(
        home: Scaffold(
          body: DesktopVideo(key: ValueKey(id), child: const SizedBox.expand()),
        ),
      );
      await tester.pumpWidget(clip(1));
      final rotate = find.byIcon(Icons.rotate_right_rounded);
      expect(tester.getSize(rotate), const Size.square(84));
      final position = tester.getCenter(rotate);
      for (final turns in [1, 2, 3, 0, 1]) {
        await tester.tap(rotate);
        await tester.pump();
        expect(
          tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns,
          turns,
        );
        expect(tester.getCenter(rotate), position);
      }
      await tester.pumpWidget(clip(2));
      expect(
        tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns,
        0,
      );
    },
  );
}
