import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

/// Payloads of our own two QR codes. Any other QR code in view (for example another
/// group's) is ignored. Uppercase letters, digits and '-' keep the code at QR version 1
/// (21×21 modules), the easiest size to read from a distance.
class QrCodes {
  static const robot = 'YTU-CDTP-9G-ROBOT';
  static const station = 'YTU-CDTP-9G-STATION';
}

enum QrRole { robot, station }

QrRole? roleOfPayload(String? payload) => switch (payload?.trim()) {
      QrCodes.robot => QrRole.robot,
      QrCodes.station => QrRole.station,
      _ => null,
    };

/// One of our QR codes found in a frame. Corners are in pixels of the upright frame,
/// in the order the scanner reports them (top-left, top-right, bottom-right, bottom-left).
class QrSighting {
  const QrSighting(this.role, this.corners, this.frame);
  final QrRole role;
  final List<Offset> corners;
  final Size frame;

  Offset get center => corners.reduce((a, b) => a + b) / corners.length.toDouble();

  /// Mean edge length in pixels (the code's apparent size).
  double get sidePx {
    var s = 0.0;
    for (var i = 0; i < 4; i++) {
      s += (corners[(i + 1) % 4] - corners[i]).distance;
    }
    return s / 4;
  }

  /// Angle of the code's "up" direction from the image vertical, degrees,
  /// positive when the top leans towards image-right.
  double get uprightAngleDeg {
    final up = ((corners[0] - corners[3]) + (corners[1] - corners[2])) / 2; // bottom → top
    return math.atan2(up.dx, -up.dy) * 180 / math.pi;
  }

  /// Corners normalised to 0-1 (for drawing over the preview).
  List<Offset> get normalised => [for (final c in corners) Offset(c.dx / frame.width, c.dy / frame.height)];

  QrSighting rotated180() => QrSighting(
        role,
        [for (final c in corners) Offset(frame.width - c.dx, frame.height - c.dy)],
        frame,
      );
}

/// Side-view measurement: the phone looks at the robot's side from about 75 cm,
/// the robot drives across the picture, the station code is fixed in the scene.
///
/// * Distance: the robot code's real size is the ruler (metres per pixel at the robot).
/// * Position: horizontal offset of the robot code from the station code, in metres.
/// * Heading: robot forward points to image-right (0) or image-left (π), set up once.
/// * Tilt: rotation of the robot code relative to the station code (which hangs level),
///   minus a zero offset taken while the robot stands upright.
class SideView {
  const SideView({
    required this.qrSizeM,
    required this.forwardIsRight,
    this.tiltOffsetDeg = 0,
  });

  final double qrSizeM;
  final bool forwardIsRight;
  final double tiltOffsetDeg;

  double get heading => forwardIsRight ? 0 : math.pi;

  /// Metres per pixel at the depth of [s].
  double scale(QrSighting s) => qrSizeM / s.sidePx;

  /// Robot position along the floor, metres from the station code (+x = image-right).
  /// [stationCenterPx] is the station code's centre (live, or remembered from setup).
  double positionM(QrSighting robot, Offset stationCenterPx, {double? metresPerPx}) =>
      (robot.center.dx - stationCenterPx.dx) * (metresPerPx ?? scale(robot));

  /// Robot tilt in degrees; positive = leaning towards its front.
  double tiltDeg(QrSighting robot, {QrSighting? station}) {
    final ref = station?.uprightAngleDeg ?? 0;
    final raw = robot.uprightAngleDeg - ref;
    return (forwardIsRight ? raw : -raw) - tiltOffsetDeg;
  }

  /// Raw tilt without the zero offset (used to take the offset during setup).
  double rawTiltDeg(QrSighting robot, {QrSighting? station}) =>
      SideView(qrSizeM: qrSizeM, forwardIsRight: forwardIsRight).tiltDeg(robot, station: station);
}

/// Smooths the metres-per-pixel scale; the code's apparent size jitters by about a pixel.
class ScaleFilter {
  double? _v;
  double update(double x) {
    _v = _v == null ? x : _v! * 0.85 + x * 0.15;
    return _v!;
  }

  void reset() => _v = null;
}
