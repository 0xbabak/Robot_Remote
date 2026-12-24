import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import '../../analysis/motion.dart';
import '../../models/calibration.dart';
import '../../vision/camera_session.dart';

/// Camera preview with the QR tracking overlay. Overlay coordinates are normalised to the
/// upright analysed frame; with [Calibration.flip180] the preview is turned as well.
class TrackingView extends StatelessWidget {
  const TrackingView({
    super.key,
    required this.session,
    required this.calibration,
    this.pose,
    this.trail = const [],
  });

  final CameraSession session;
  final Calibration calibration;
  final RobotPose? pose;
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
          Transform.rotate(angle: calibration.flip180 ? math.pi : 0, child: CameraPreview(c)),
          CustomPaint(painter: TrackingPainter(calibration: calibration, pose: pose, trail: trail)),
        ]),
      ),
    );
  }
}

class TrackingPainter extends CustomPainter {
  TrackingPainter({required this.calibration, this.pose, this.trail = const []});

  final Calibration calibration;
  final RobotPose? pose;
  final List<Offset> trail;

  @override
  void paint(Canvas canvas, Size size) {
    Offset px(Offset n) => Offset(n.dx * size.width, n.dy * size.height);

    // Remembered station position (origin of the distance axis).
    final sc = calibration.stationCenter;
    if (sc != null) {
      final x = sc.dx * size.width;
      final dash = Paint()
        ..color = Colors.greenAccent.withValues(alpha: 0.6)
        ..strokeWidth = 1.5;
      for (var y = 0.0; y < size.height; y += 14) {
        canvas.drawLine(Offset(x, y), Offset(x, y + 7), dash);
      }
    }

    // Trail of the robot code centre.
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
    code(pose.robotCorners,
        Colors.orangeAccent, pose.tiltDeg == null ? 'ROBOT' : 'ROBOT  ${pose.tiltDeg!.toStringAsFixed(1)}°');

    // Forward arrow from the robot code.
    final c = pose.centerImg;
    if (c != null && pose.robotCorners != null) {
      final rc = [for (final p in pose.robotCorners!) px(p)];
      final side = (rc[1] - rc[0]).distance;
      final dir = calibration.forwardIsRight ? 1.0 : -1.0;
      final from = px(c) + Offset(dir * side * 0.7, 0);
      final to = from + Offset(dir * side * 0.9, 0);
      final arrow = Paint()
        ..color = Colors.orangeAccent
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(from, to, arrow);
      canvas.drawLine(to, to + Offset(-dir * 10, -7), arrow);
      canvas.drawLine(to, to + Offset(-dir * 10, 7), arrow);
      _label(canvas, 'ÖN', to + Offset(dir > 0 ? 4 : -24, -20), Colors.orangeAccent);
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
