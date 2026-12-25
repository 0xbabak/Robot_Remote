import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

/// Our three ArUco markers (dictionary 5x5_1000), all lying flat and facing up:
/// on top of the robot, on top of the medicine box (which sits on the robot) and on top
/// of the charging station. Uncommon IDs so that another group's markers (usually small
/// IDs) are not taken for ours; every other ID is ignored.
///
/// The robot marker is stuck with its printed top edge towards the robot's front.
class MarkerIds {
  static const dictionary = '5x5_1000';
  static const robot = 917;
  static const station = 918;
  static const box = 919;

  /// Printed edge length (outer black square), metres.
  static const robotSizeM = 0.05;
  static const stationSizeM = 0.05;
  static const boxSizeM = 0.035;

  /// Focal length / frame width of a typical phone main camera (≈ 66° horizontal view).
  static const focalNorm = 0.77;

  /// Inner 5×5 bits (1 = white), row by row, as produced by OpenCV.
  static const bits = <int, List<List<int>>>{
    917: [
      [1, 0, 1, 1, 1],
      [1, 1, 1, 1, 0],
      [1, 0, 1, 0, 0],
      [0, 1, 1, 1, 1],
      [0, 1, 0, 0, 0],
    ],
    918: [
      [1, 0, 1, 1, 1],
      [1, 1, 1, 1, 0],
      [0, 1, 0, 1, 0],
      [0, 0, 0, 0, 1],
      [0, 0, 1, 0, 1],
    ],
    919: [
      [1, 0, 1, 1, 1],
      [1, 1, 1, 0, 1],
      [1, 1, 1, 0, 1],
      [0, 0, 1, 0, 0],
      [0, 0, 0, 0, 1],
    ],
  };

  static Map<String, dynamic> toJson() => {
        'dictionary': dictionary,
        'robot': {'id': robot, 'sizeM': robotSizeM},
        'station': {'id': station, 'sizeM': stationSizeM},
        'box': {'id': box, 'sizeM': boxSizeM},
        'focalNorm': focalNorm,
      };
}

enum MarkerRole { robot, station, box }

MarkerRole? roleOfId(int id) => switch (id) {
      MarkerIds.robot => MarkerRole.robot,
      MarkerIds.station => MarkerRole.station,
      MarkerIds.box => MarkerRole.box,
      _ => null,
    };

double sizeOf(MarkerRole r) => switch (r) {
      MarkerRole.robot => MarkerIds.robotSizeM,
      MarkerRole.station => MarkerIds.stationSizeM,
      MarkerRole.box => MarkerIds.boxSizeM,
    };

/// One of our markers found in a frame. Corners are pixels of the upright frame in the
/// marker's own order: top-left, top-right, bottom-right, bottom-left.
class MarkerSighting {
  const MarkerSighting(this.role, this.corners, this.frame);
  final MarkerRole role;
  final List<Offset> corners;
  final Size frame;

  Offset get center => corners.reduce((a, b) => a + b) / corners.length.toDouble();

  /// Mean edge length in pixels.
  double get sidePx {
    var s = 0.0;
    for (var i = 0; i < 4; i++) {
      s += (corners[(i + 1) % 4] - corners[i]).distance;
    }
    return s / 4;
  }

  List<Offset> get normalised => [for (final c in corners) Offset(c.dx / frame.width, c.dy / frame.height)];
}

/// Minimal 3-vector.
class V3 {
  const V3(this.x, this.y, this.z);
  final double x, y, z;
  V3 operator +(V3 o) => V3(x + o.x, y + o.y, z + o.z);
  V3 operator -(V3 o) => V3(x - o.x, y - o.y, z - o.z);
  V3 operator *(double k) => V3(x * k, y * k, z * k);
  V3 operator -() => V3(-x, -y, -z);
  double dot(V3 o) => x * o.x + y * o.y + z * o.z;
  V3 cross(V3 o) => V3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x);
  double get length => math.sqrt(dot(this));
  V3 get unit => this * (1 / length);
  List<double> toList() => [x, y, z];
  @override
  String toString() => '(${x.toStringAsFixed(3)}, ${y.toStringAsFixed(3)}, ${z.toStringAsFixed(3)})';
}

/// Pinhole camera; principal point at the frame centre.
class Intrinsics {
  const Intrinsics(this.f, this.cx, this.cy);
  final double f, cx, cy;

  /// [focalNorm] is the focal length divided by the frame width.
  factory Intrinsics.forFrame(Size frame, [double focalNorm = MarkerIds.focalNorm]) =>
      Intrinsics(focalNorm * frame.width, frame.width / 2, frame.height / 2);

  Offset project(V3 p) => Offset(cx + f * p.x / p.z, cy + f * p.y / p.z);
}

/// Position and orientation of a marker in camera coordinates (x right, y down, z forward).
/// The axes are the marker's own: x = towards its right edge, y = towards its printed top
/// edge, z = out of its face (OpenCV convention).
class Pose3 {
  const Pose3(this.xAxis, this.yAxis, this.zAxis, this.t);
  final V3 xAxis, yAxis, zAxis, t;
}

/// Pose of a square marker of edge [sizeM] from its 4 image corners (planar homography
/// decomposition). Returns null for degenerate input.
Pose3? poseFromSquare(List<Offset> corners, double sizeM, Intrinsics k) {
  if (corners.length != 4) return null;
  final h = sizeM / 2;
  const model = [Offset(-1, 1), Offset(1, 1), Offset(1, -1), Offset(-1, -1)];
  // Homography from marker plane (X, Y) to normalised image coordinates (u, v).
  final a = List.generate(8, (_) => List.filled(9, 0.0));
  for (var i = 0; i < 4; i++) {
    final x = model[i].dx * h, y = model[i].dy * h;
    final u = (corners[i].dx - k.cx) / k.f, v = (corners[i].dy - k.cy) / k.f;
    a[2 * i]
      ..setAll(0, [x, y, 1, 0, 0, 0, -u * x, -u * y])
      ..[8] = u;
    a[2 * i + 1]
      ..setAll(0, [0, 0, 0, x, y, 1, -v * x, -v * y])
      ..[8] = v;
  }
  final s = _solve8(a);
  if (s == null) return null;
  final h1 = V3(s[0], s[3], s[6]);
  final h2 = V3(s[1], s[4], s[7]);
  final h3 = V3(s[2], s[5], 1);
  final scale = 2 / (h1.length + h2.length);
  if (!scale.isFinite || scale == 0) return null;
  var r1 = h1 * scale, r2 = h2 * scale, t = h3 * scale;
  if (t.z < 0) {
    r1 = -r1;
    r2 = -r2;
    t = -t;
  }
  // Re-orthonormalise symmetrically (keeps x and y equally accurate).
  final a1 = r1.unit, a2 = r2.unit;
  final bis = (a1 + a2).unit, perp = (a1 - a2).unit;
  final x = (bis + perp).unit, y = (bis - perp).unit;
  return Pose3(x, y, x.cross(y), t);
}

List<double>? _solve8(List<List<double>> m) {
  const n = 8;
  for (var c = 0; c < n; c++) {
    var p = c;
    for (var r = c + 1; r < n; r++) {
      if (m[r][c].abs() > m[p][c].abs()) p = r;
    }
    if (m[p][c].abs() < 1e-12) return null;
    final tmp = m[c];
    m[c] = m[p];
    m[p] = tmp;
    for (var r = 0; r < n; r++) {
      if (r == c) continue;
      final f = m[r][c] / m[c][c];
      for (var k = c; k <= n; k++) {
        m[r][k] -= f * m[c][k];
      }
    }
  }
  return [for (var i = 0; i < n; i++) m[i][n] / m[i][i]];
}

/// Pose of a marker lying on top of the robot, found by fitting only the robot's heading,
/// its forward lean and the position to the 4 corners. The free 3D pose of a small square
/// is ill-conditioned (its tilt has a mirror solution and trades off against depth);
/// knowing which way is up (from the flat station marker) and that a two-wheeled robot only
/// turns about the vertical and leans along its length removes that.
///
/// Returns the pose and the forward lean in radians. A small, nearly face-on square has two
/// leans that fit about equally well; when both fit within the corner noise, the one
/// closest to [priorLean] (the previous frame's, else upright) is taken.
(Pose3, double) flatPose(List<Offset> corners, double sizeM, Intrinsics k, V3 up, Pose3 initial,
    {double priorLean = 0}) {
  final h = sizeM / 2;
  const model = [Offset(-1, 1), Offset(1, 1), Offset(1, -1), Offset(-1, -1)];
  var a = initial.yAxis - up * initial.yAxis.dot(up);
  a = a.length < 1e-9 ? (initial.xAxis - up * initial.xAxis.dot(up)).unit : a.unit;
  final b = up.cross(a);

  // Marker axes for heading [th] (about the vertical) and lean [ph] (about its x axis).
  (V3, V3) axes(double th, double ph) {
    final f = a * math.cos(th) + b * math.sin(th);
    return (f.cross(up), f * math.cos(ph) - up * math.sin(ph));
  }

  double perimeter(List<Offset> q) {
    var s = 0.0;
    for (var i = 0; i < 4; i++) {
      s += (q[(i + 1) % 4] - q[i]).distance;
    }
    return s;
  }

  final obsP = perimeter(corners);
  final obsC = corners.reduce((p, q) => p + q) / 4;
  final t0 = initial.t;

  // Position along the line of sight so that the marker's size and centre match.
  V3 place(V3 x, V3 y) {
    var s = t0.length;
    var ray = t0.unit;
    for (var i = 0; i < 4; i++) {
      final q = [for (final m in model) k.project(ray * s + x * (m.dx * h) + y * (m.dy * h))];
      final p = perimeter(q);
      if (p <= 0 || !p.isFinite) break;
      s *= p / obsP;
      final qc = q.reduce((p, r) => p + r) / 4;
      ray = (ray + V3((obsC.dx - qc.dx) / k.f, (obsC.dy - qc.dy) / k.f, 0) * ray.z).unit;
    }
    return ray * s;
  }

  double err(double th, double ph) {
    final (x, y) = axes(th, ph);
    final t = place(x, y);
    var e = 0.0;
    for (var i = 0; i < 4; i++) {
      final m = model[i];
      final q = k.project(t + x * (m.dx * h) + y * (m.dy * h));
      e += (q - corners[i]).distanceSquared;
    }
    return e;
  }

  double search(double centre, double halfRange, double step, double Function(double) f) {
    var best = centre, bestE = double.infinity;
    for (var v = centre - halfRange; v <= centre + halfRange + 1e-9; v += step) {
      final e = f(v);
      if (e < bestE) {
        bestE = e;
        best = v;
      }
    }
    var lo = best - step, hi = best + step;
    for (var i = 0; i < 16; i++) {
      final m1 = lo + (hi - lo) * 0.382, m2 = lo + (hi - lo) * 0.618;
      if (f(m1) < f(m2)) {
        hi = m2;
      } else {
        lo = m1;
      }
    }
    return (lo + hi) / 2;
  }

  const deg = math.pi / 180;
  // Coarse grid over every heading (the free pose can be tens of degrees off on a small
  // marker) and lean ±60°; best heading and error for every lean step.
  const n = 12; // lean steps of 5°
  final rowE = List.filled(2 * n + 1, double.infinity), rowTh = List.filled(2 * n + 1, 0.0);
  for (var j = -n; j <= n; j++) {
    for (var i = -18; i < 18; i++) {
      final e = err(i * 10 * deg, j * 5 * deg);
      if (e < rowE[j + n]) {
        rowE[j + n] = e;
        rowTh[j + n] = i * 10 * deg;
      }
    }
  }
  final minima = [
    for (var j = 0; j <= 2 * n; j++)
      if ((j == 0 || rowE[j] <= rowE[j - 1]) && (j == 2 * n || rowE[j] <= rowE[j + 1])) j
  ];
  var pick = minima.reduce((p, q) => rowE[p] <= rowE[q] ? p : q);
  final tol = rowE[pick] + math.max(2.0, rowE[pick]); // px², within the corner noise
  double off(int j) => ((j - n) * 5 * deg - priorLean).abs();
  for (final j in minima) {
    if (rowE[j] <= tol && off(j) < off(pick)) pick = j;
  }
  var th = rowTh[pick], ph = (pick - n) * 5 * deg;
  th = search(th, 10 * deg, 2 * deg, (v) => err(v, ph));
  ph = search(ph, 5 * deg, 1 * deg, (v) => err(th, v));
  th = search(th, 2 * deg, 0.5 * deg, (v) => err(v, ph));
  ph = search(ph, 1 * deg, 0.25 * deg, (v) => err(th, v));
  th = search(th, 0.5 * deg, 0.1 * deg, (v) => err(v, ph));
  final (x, y) = axes(th, ph);
  return (Pose3(x, y, x.cross(y), place(x, y)), ph);
}

/// The floor, in camera coordinates: an origin and three axes (right, forward, up).
/// Normally taken from the station marker lying flat on top of the station: X along its
/// right edge, Y along its printed top edge, up out of its face. Metres; heading is
/// counter-clockwise seen from above, so a left turn is positive.
class FloorFrame {
  const FloorFrame(this.origin, this.right, this.forward, this.up);

  /// Floor frame of a flat station marker.
  factory FloorFrame.ofStation(Pose3 s) => FloorFrame(s.t, s.xAxis, s.yAxis, s.zAxis);

  /// Floor frame without a station: [up] and the camera's right edge, around [origin].
  factory FloorFrame.fromUp(V3 origin, V3 up) {
    var r = const V3(1, 0, 0) - up * up.x;
    r = r.length < 1e-6 ? (const V3(0, 0, 1) - up * up.z).unit : r.unit;
    return FloorFrame(origin, r, up.cross(r), up);
  }

  final V3 origin, right, forward, up;

  Offset floorOf(V3 p) {
    final d = p - origin;
    return Offset(d.dot(right), d.dot(forward));
  }

  /// Heading of a direction on the floor, radians.
  double headingOf(V3 dir) => math.atan2(dir.dot(forward), dir.dot(right));

  /// Robot measurements from an exact pose of its top marker.
  ({Offset position, double heading, double tiltDeg}) robot(Pose3 r) {
    var f = r.yAxis - up * r.yAxis.dot(up);
    f = f.length < 1e-9 ? r.yAxis : f.unit;
    return (
      position: floorOf(r.t),
      heading: headingOf(f),
      tiltDeg: math.atan2(r.zAxis.dot(f), r.zAxis.dot(up)) * 180 / math.pi,
    );
  }

  /// Robot measurements from the 4 corners of its top marker in one frame
  /// (see [flatPose]). [priorLean] is the previous frame's lean in degrees.
  ({Offset position, double heading, double tiltDeg, double distanceM})? measure(
    List<Offset> corners,
    double sizeM,
    Intrinsics k, {
    double priorLeanDeg = 0,
  }) {
    final free = poseFromSquare(corners, sizeM, k);
    if (free == null) return null;
    final (p, _) = flatPose(corners, sizeM, k, up, free, priorLean: priorLeanDeg * math.pi / 180);
    final m = robot(p);
    return (position: m.position, heading: m.heading, tiltDeg: m.tiltDeg, distanceM: p.t.length);
  }
}

/// Low-pass filter for an angle (radians), handling the ±π wrap.
class AngleFilter {
  AngleFilter([this.alpha = 0.35]);
  final double alpha;
  double? _v;
  double update(double a) {
    if (_v == null) return _v = a;
    var d = a - _v!;
    while (d > math.pi) {
      d -= 2 * math.pi;
    }
    while (d < -math.pi) {
      d += 2 * math.pi;
    }
    _v = _v! + alpha * d;
    return _v!;
  }

  void reset() => _v = null;
}
