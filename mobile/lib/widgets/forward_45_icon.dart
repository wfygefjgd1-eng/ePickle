import 'package:flutter/material.dart';

/// A closed, lightweight ring around the skip duration, without an arrow.
class Forward45Icon extends StatelessWidget {
  const Forward45Icon({
    super.key,
    required this.size,
    required this.color,
    this.shadows,
  });
  static const double idleAlpha = 0.24;
  static const double portraitBottom = 112;
  static const double landscapeBottom = 100;
  final double size;
  final Color color;
  final List<Shadow>? shadows;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(
      painter: _Forward45RingPainter(color: color, shadows: shadows),
      child: Center(
        child: Text(
          '45',
          style: TextStyle(
            fontSize: size * 0.40,
            height: 1,
            fontWeight: FontWeight.w700,
            color: color,
            shadows: shadows,
          ),
        ),
      ),
    ),
  );
}

class _Forward45RingPainter extends CustomPainter {
  _Forward45RingPainter({required this.color, this.shadows});
  final Color color;
  final List<Shadow>? shadows;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.34;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.065
      ..color = color;
    for (final shadow in shadows ?? const <Shadow>[]) {
      final shadowPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke.strokeWidth
        ..color = shadow.color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, shadow.blurRadius);
      canvas.drawCircle(center + shadow.offset, radius, shadowPaint);
    }
    canvas.drawCircle(center, radius, stroke);
  }

  @override
  bool shouldRepaint(_Forward45RingPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.shadows != shadows;
}
