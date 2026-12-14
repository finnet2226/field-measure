import 'package:flutter/material.dart';

/// Капля-ручка: тонкий хвостик от точки контура к круглой «капле», за которую её тянут.
class DropHandlePainter extends CustomPainter {
  final Color color;
  final double k;
  DropHandlePainter(this.color, this.k);

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final r = 19.0 * k;
    final cy = size.height - r - 3;
    final tipY = cy - r * 1.9;
    // хвостик
    canvas.drawLine(Offset(cx, 2), Offset(cx, tipY + 2),
        Paint()
          ..color = Colors.black54
          ..strokeWidth = 3.5);
    canvas.drawLine(Offset(cx, 2), Offset(cx, tipY + 2),
        Paint()
          ..color = color
          ..strokeWidth = 1.8);
    // капля остриём вверх
    final drop = Path()
      ..moveTo(cx, tipY)
      ..quadraticBezierTo(cx + r * .35, cy - r * 1.05, cx + r * .87, cy - r * .5)
      ..arcToPoint(Offset(cx - r * .87, cy - r * .5), radius: Radius.circular(r), largeArc: true)
      ..quadraticBezierTo(cx - r * .35, cy - r * 1.05, cx, tipY)
      ..close();
    canvas.drawShadow(drop, Colors.black, 3, false);
    canvas.drawPath(drop, Paint()..color = color);
    canvas.drawPath(drop,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.black87);
    // перекрестие
    final c = Paint()
      ..color = Colors.black87
      ..strokeWidth = 1.6;
    canvas.drawLine(Offset(cx - r * .45, cy), Offset(cx + r * .45, cy), c);
    canvas.drawLine(Offset(cx, cy - r * .45), Offset(cx, cy + r * .45), c);
  }

  @override
  bool shouldRepaint(DropHandlePainter old) => old.color != color || old.k != k;
}
