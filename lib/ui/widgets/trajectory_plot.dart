import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Top-down plot of the robot's path measured by the camera (floor metres).
class TrajectoryPlot extends StatelessWidget {
  const TrajectoryPlot({super.key, required this.points, this.station, this.stationRadiusM = 0.15, this.height = 220});

  final List<Offset> points;
  final Offset? station;
  final double stationRadiusM;
  final double height;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      return SizedBox(height: 60, child: Center(child: Text('Kamera izi yok', style: TextStyle(color: Colors.grey.shade600))));
    }
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(painter: _TrajPainter(points, station, stationRadiusM, Theme.of(context).colorScheme.primary)),
    );
  }
}

class _TrajPainter extends CustomPainter {
  _TrajPainter(this.points, this.station, this.radius, this.color);
  final List<Offset> points;
  final Offset? station;
  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final all = [...points, if (station != null) ...[station! - Offset(radius, radius), station! + Offset(radius, radius)]];
    var minX = all.map((p) => p.dx).reduce(math.min), maxX = all.map((p) => p.dx).reduce(math.max);
    var minY = all.map((p) => p.dy).reduce(math.min), maxY = all.map((p) => p.dy).reduce(math.max);
    final span = math.max(0.5, math.max(maxX - minX, maxY - minY)) * 1.15;
    final cx = (minX + maxX) / 2, cy = (minY + maxY) / 2;
    minX = cx - span / 2;
    maxX = cx + span / 2;
    minY = cy - span / 2;
    maxY = cy + span / 2;
    const pad = 8.0;
    final side = math.min(size.width, size.height) - 2 * pad;
    final ox = (size.width - side) / 2, oy = (size.height - side) / 2;
    // y grows away from the camera, so it is drawn upwards.
    Offset map(Offset f) => Offset(ox + (f.dx - minX) / span * side, oy + side - (f.dy - minY) / span * side);
    final scale = side / span;

    canvas.drawRect(Rect.fromLTWH(ox, oy, side, side), Paint()..color = const Color(0xFFF1F4F6));
    final grid = Paint()
      ..color = const Color(0xFFD9DFE4)
      ..strokeWidth = 1;
    for (var g = (minX / 0.25).ceil() * 0.25; g <= maxX; g += 0.25) {
      canvas.drawLine(map(Offset(g, minY)), map(Offset(g, maxY)), grid);
    }
    for (var g = (minY / 0.25).ceil() * 0.25; g <= maxY; g += 0.25) {
      canvas.drawLine(map(Offset(minX, g)), map(Offset(maxX, g)), grid);
    }

    if (station != null) {
      canvas.drawCircle(map(station!), radius * scale, Paint()..color = Colors.green.withValues(alpha: 0.25));
      canvas.drawCircle(
          map(station!),
          radius * scale,
          Paint()
            ..color = Colors.green
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2);
    }

    final path = Path()..moveTo(map(points.first).dx, map(points.first).dy);
    for (final p in points.skip(1)) {
      path.lineTo(map(p).dx, map(p).dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 2.5
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round);
    canvas.drawCircle(map(points.first), 6, Paint()..color = Colors.blueGrey);
    canvas.drawCircle(map(points.last), 6, Paint()..color = Colors.deepOrange);

    final tp = TextPainter(
      text: const TextSpan(text: '■ başlangıç  ■ bitiş  · ızgara 25 cm', style: TextStyle(fontSize: 10, color: Colors.black54)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(ox + 4, oy + 4));
  }

  @override
  bool shouldRepaint(covariant _TrajPainter old) => old.points != points || old.station != station;
}
