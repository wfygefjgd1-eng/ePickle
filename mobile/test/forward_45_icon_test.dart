import 'package:epickle/widgets/forward_45_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('skip icon paints only a closed stroke circle without an arrow', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: Forward45Icon(
            size: 84,
            color: Colors.white.withValues(alpha: Forward45Icon.idleAlpha),
          ),
        ),
      ),
    );
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(Forward45Icon),
        matching: find.byType(CustomPaint),
      ),
    );
    void draw(Canvas canvas) => paint.painter!.paint(canvas, const Size(84, 84));
    expect(draw, paints..circle(style: PaintingStyle.stroke));
    expect(draw, paintsExactlyCountTimes(#drawCircle, 1));
    expect(draw, paintsExactlyCountTimes(#drawPath, 0));
    expect(draw, paintsExactlyCountTimes(#drawArc, 0));
    expect(find.text('45'), findsOneWidget);
    final text = tester.widget<Text>(find.text('45'));
    expect(text.style!.color!.a, closeTo(0.24, 0.01));
    expect(Forward45Icon.portraitBottom, 112);
    expect(Forward45Icon.landscapeBottom, 100);
  });
}
