import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import '../../analysis/motion.dart';
import '../../vision/camera_session.dart';

/// Camera preview with the ArUco tracking overlay. Overlay coordinates are normalised to the
/// upright analysed frame.
class TrackingView extends StatelessWidget {
  const TrackingView({
    super.key,
    required this.session,
    this.pose,
    this.stationCorners,
    this.trail = const [],
  });

  final CameraSession session;
  final RobotPose? pose;

  /// Smoothed station marker (shown dashed while the live one is hidden).
  final List<Offset>? stationCorners;
  final List<Offset> trail;

  @override
  Widget build(BuildContext context) {
    final c = session.controller;
    if (c == null || !c.value.isInitialized) {
      return Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: session.error != null
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text(session.error!, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center),
              )
            : const CircularProgressIndicator(color: Colors.white),
      );
    }
    return Container(
      color: Colors.black,
      alignment: Alignment.center,
      child: AspectRatio(
        aspectRatio: session.aspectRatio,
        child: Stack(fit: StackFit.expand, children: [
          CameraPreview(c),
          CustomPaint(painter: TrackingPainter(pose: pose, stationCorners: stationCorners, trail: trail)),
        ]),
      ),
    );
  }
}

class TrackingPainter extends CustomPainter {
  TrackingPainter({this.pose, this.stationCorners, this.trail = const []});

  final RobotPose? pose;
  final List<Offset>? stationCorners;
  final List<Offset> trail;

  @override
  void paint(Canvas canvas, Size size) {
    Offset px(Offset n) => Offset(n.dx * size.width, n.dy * size.height);

    // Smoothed station marker (origin of the floor), dashed.
    final sc = stationCorners;
    if (sc != null && sc.length == 4) {
      final dash = Paint()
        ..color = Colors.greenAccent.withValues(alpha: 0.7)
        ..strokeWidth = 1.5;
      for (var i = 0; i < 4; i++) {
        final a = px(sc[i]), b = px(sc[(i + 1) % 4]);
        final len = (b - a).distance;
        if (len < 1) continue;
        final u = (b - a) / len;
        for (var d = 0.0; d < len; d += 8) {
          canvas.drawLine(a + u * d, a + u * math.min(d + 4, len), dash);
        }
      }
    }

    // Trail of the robot marker centre.
    if (trail.length >= 2) {
      final p = Paint()
        ..color = Colors.cyanAccent
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      final path = Path()..moveTo(px(trail.first).dx, px(trail.first).dy);
      for (final t in trail.skip(1)) {
        path.lineTo(px(t).dx, px(t).dy);
      }
      canvas.drawPath(path, p);
    }

    final pose = this.pose;
    if (pose == null) return;

    void code(List<Offset>? corners, Color color, String text) {
      if (corners == null || corners.length != 4) return;
      final pts = [for (final c in corners) px(c)];
      final path = Path()..addPolygon(pts, true);
      canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.18));
      canvas.drawPath(
          path,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3);
      final top = pts.reduce((a, b) => a.dy < b.dy ? a : b);
      _label(canvas, text, Offset(top.dx - 10, top.dy - 22), color);
    }

    code(pose.stationCorners, Colors.greenAccent, 'İSTASYON');
    code(pose.boxCorners, Colors.lightBlueAccent, 'İLAÇ KUTUSU');
    code(
      pose.robotCorners,
      Colors.orangeAccent,
      [
        'ROBOT',
        if (pose.tiltDeg != null) 'eğim ${pose.tiltDeg!.toStringAsFixed(1)}°',
        if (pose.heading != null) 'yön ${(pose.heading! * 180 / math.pi).toStringAsFixed(0)}°',
      ].join('  '),
    );

    // Forward arrow towards the robot marker's printed top edge (the robot's front).
    final c = pose.centerImg;
    if (c != null && pose.robotCorners != null) {
      final rc = [for (final p in pose.robotCorners!) px(p)];
      final centre = px(c);
      final front = (rc[0] + rc[1]) / 2;
      final v = front - centre;
      final len = math.max(v.distance, 8.0);
      final u = v / len;
      final n = Offset(-u.dy, u.dx);
      final from = centre + u * (len + 6);
      final to = from + u * len * 1.6;
      final arrow = Paint()
        ..color = Colors.orangeAccent
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(from, to, arrow);
      canvas.drawLine(to, to - u * 10 + n * 7, arrow);
      canvas.drawLine(to, to - u * 10 - n * 7, arrow);
      _label(canvas, 'ÖN', to + Offset(u.dx >= 0 ? 4 : -24, -20), Colors.orangeAccent);
    }
  }

  void _label(Canvas canvas, String text, Offset at, Color color) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          shadows: const [Shadow(blurRadius: 3, color: Colors.black)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(covariant TrackingPainter old) => true;
}
