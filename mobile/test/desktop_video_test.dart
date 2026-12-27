import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:epickle/widgets/playback_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'one mute button on each platform with its intended size and edge',
    (tester) async {
      final desktop = defaultTargetPlatform == TargetPlatform.windows;
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                const SizedBox.expand(),
                PlayerMuteButton(
                  muted: true,
                  immersive: false,
                  onPressed: () => taps++,
                ),
              ],
            ),
          ),
        ),
      );
      final button = find.byKey(const ValueKey('player_mute'));
      expect(button, findsOneWidget);
      expect(tester.getSize(button), Size.square(desktop ? 54 : 84));
      expect(tester.getCenter(button).dx, desktop ? 761 : 752);
      await tester.tap(button);
      expect(taps, 1);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'desktop rotation leaves the control upright and resets per clip',
    (tester) async {
      Widget clip(int id) => MaterialApp(
        home: Scaffold(
          body: DesktopVideo(key: ValueKey(id), child: const SizedBox.expand()),
        ),
      );
      await tester.pumpWidget(clip(1));
      final rotate = find.byTooltip('顺时针旋转 90°');
      expect(tester.getBottomLeft(rotate), const Offset(16, 524));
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
