import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import '../models/settings.dart';
import '../vision/marker_geometry.dart';

enum MotionState { unknown, staticBalance, moving, turning, recovering, fallen }

enum MoveDir { none, forward, backward, left, right }

extension MotionStateText on MotionState {
  String get label => switch (this) {
        MotionState.unknown => 'Belirsiz',
        MotionState.staticBalance => 'Statik denge',
        MotionState.moving => 'Hareket ediyor',
        MotionState.turning => 'Dönüyor',
        MotionState.recovering => 'Toparlanıyor',
        MotionState.fallen => 'Devrildi',
      };
}

extension MoveDirText on MoveDir {
  String get label => switch (this) {
        MoveDir.none => '—',
        MoveDir.forward => 'İleri',
        MoveDir.backward => 'Geri',
        MoveDir.left => 'Sol',
        MoveDir.right => 'Sağ',
      };
}

/// Text for one entry of a test's event log (state changes and named events).
String eventLabel(Map<String, dynamic> e) => switch (e['event']) {
      'charge_start' => 'ŞARJ BAŞLADI',
      'latched' => 'İSTASYONA KENETLENDİ',
      final String other => other,
      _ => MotionState.values.asNameMap()[e['state']]?.label ?? '—',
    };

/// Direction text of an event, empty when it has none.
String eventDirLabel(Map<String, dynamic> e) {
  final d = MoveDir.values.asNameMap()[e['dir']];
  return d == null || d == MoveDir.none ? '' : d.label;
}

double wrapAngle(double a) {
  while (a > math.pi) {
    a -= 2 * math.pi;
  }
  while (a < -math.pi) {
    a += 2 * math.pi;
  }
  return a;
}

double radToDeg(double r) => r * 180 / math.pi;

/// Robot state measured by the phone camera for one frame (ArUco markers on top).
class RobotPose {
  const RobotPose({
    required this.t,
    this.robotCorners,
    this.stationCorners,
    this.boxCorners,
    this.position,
    this.heading,
    this.tiltDeg,
    this.distanceM,
  });

  /// Seconds since the test started.
  final double t;

  /// Normalised corners of the robot / station / medicine box markers (for the overlay).
  final List<Offset>? robotCorners, stationCorners, boxCorners;

  /// Robot position on the floor in metres, relative to the station marker (or, when the
  /// station has not been seen, to where the robot was first seen).
  final Offset? position;

  /// Direction of the robot's front on the floor, radians, counter-clockwise seen from above.
  final double? heading;

  /// Forward lean of the robot from its top marker, degrees (positive = towards its front).
  final double? tiltDeg;

  /// Camera-to-robot-marker distance, metres.
  final double? distanceM;

  bool get visible => position != null;
  bool get stationVisible => stationCorners != null;
  bool get boxVisible => boxCorners != null;

  Offset? get centerImg =>
      robotCorners == null ? null : robotCorners!.reduce((a, b) => a + b) / robotCorners!.length.toDouble();
}

/// Turns marker sightings into floor measurements, frame by frame, with light smoothing.
/// No setup is needed: the marker IDs and sizes are fixed ([MarkerIds]) and the floor is
/// taken from the station marker lying flat on the station.
class MarkerPoseEstimator {
  MarkerPoseEstimator();

  final _heading = AngleFilter(0.4);
  Offset? _pos;
  double? _tilt;
  double _lastSeen = -1e9;

  /// Station marker corners, smoothed over all frames (the station does not move).
  List<Offset>? _station;
  Size? _stationFrame;
  FloorFrame? _floor;
  bool _floorFromStation = false;

  /// Station marker corners as currently smoothed, normalised (for the overlay).
  List<Offset>? get stationCorners => _station == null || _stationFrame == null
      ? null
      : [for (final c in _station!) Offset(c.dx / _stationFrame!.width, c.dy / _stationFrame!.height)];

  bool get hasStation => _station != null;

  /// Whether positions are relative to the station marker.
  bool get floorFromStation => _floorFromStation;

  /// Picks the floor again at the next robot sighting (call at the start of a test, so that
  /// one floor is used for the whole test).
  void resetFloor() {
    _floor = null;
    _floorFromStation = false;
    _pos = null;
  }

  void _addStation(MarkerSighting s) {
    if (_station == null || _stationFrame != s.frame) {
      _station = s.corners;
      _stationFrame = s.frame;
    } else {
      _station = [for (var i = 0; i < 4; i++) Offset.lerp(_station![i], s.corners[i], 0.15)!];
    }
    if (_floorFromStation) _floor = _stationFloor();
  }

  FloorFrame? _stationFloor() {
    final p = _station == null
        ? null
        : poseFromSquare(_station!, MarkerIds.stationSizeM, Intrinsics.forFrame(_stationFrame!));
    return p == null ? null : FloorFrame.ofStation(p);
  }

  RobotPose update(double t, Map<MarkerRole, MarkerSighting> found) {
    final robot = found[MarkerRole.robot];
    final station = found[MarkerRole.station];
    if (station != null) _addStation(station);
    Offset? pos;
    double? heading, tilt, dist;
    if (robot != null) {
      final k = Intrinsics.forFrame(robot.frame);
      if (_floor == null) {
        final sf = _stationFloor();
        if (sf != null) {
          _floor = sf;
          _floorFromStation = true;
        } else {
          // No station yet: up from the robot's own marker (it stands upright at the start),
          // origin where it is now.
          final free = poseFromSquare(robot.corners, MarkerIds.robotSizeM, k);
          if (free != null) {
            _floor = FloorFrame.fromUp(free.t, free.zAxis);
          }
        }
      }
      final m = _floor?.measure(robot.corners, MarkerIds.robotSizeM, k,
          priorLeanDeg: t - _lastSeen > 0.5 ? 0 : (_tilt ?? 0));
      if (m != null) {
        if (t - _lastSeen > 0.5) {
          _pos = null;
          _tilt = null;
          _heading.reset();
        }
        _lastSeen = t;
        _pos = _pos == null ? m.position : Offset.lerp(_pos, m.position, 0.5);
        _tilt = _tilt == null ? m.tiltDeg : _tilt! + (m.tiltDeg - _tilt!) * 0.5;
        pos = _pos;
        heading = _heading.update(m.heading);
        tilt = _tilt;
        dist = m.distanceM;
      }
    }
    return RobotPose(
      t: t,
      robotCorners: robot?.normalised,
      stationCorners: station?.normalised,
      boxCorners: found[MarkerRole.box]?.normalised,
      position: pos,
      heading: heading,
      tiltDeg: tilt,
      distanceM: dist,
    );
  }
}

class MotionSnapshot {
  const MotionSnapshot({
    this.state = MotionState.unknown,
    this.dir = MoveDir.none,
    this.speed = 0,
    this.yawRateDps = 0,
    this.position,
    this.heading,
    this.stillSince,
  });

  final MotionState state;
  final MoveDir dir;

  /// Speed on the floor, m/s.
  final double speed;
  final double yawRateDps;

  /// Smoothed floor position.
  final Offset? position;
  final double? heading;

  /// Time of the last real movement (≥ 3 cm or ≥ 8°). When the robot is static this is
  /// the moment it actually stopped; the speed window itself lags by a fraction of a second.
  final double? stillSince;
}

class _Sample {
  _Sample(this.t, this.pos, this.heading);
  final double t;
  final Offset pos;
  final double? heading; // unwrapped
}

/// Turns the camera pose stream (plus the robot's tilt) into a debounced motion state:
/// moving / turning / static balance from the camera, recovering / fallen from the tilt.
class MotionAnalyzer {
  MotionAnalyzer(this.settings);

  final AppSettings settings;
  static const _window = 0.7;
  static const _debounce = 0.3;

  final _win = <_Sample>[];
  double? _prevHeading;
  double _unwrapped = 0;
  double? lastKnownHeading;
  double _lastVisibleT = -1e9;

  Offset? _anchorPos;
  double? _anchorHeading;
  double? _lastMoveT;

  MotionState _state = MotionState.unknown;
  MoveDir _dir = MoveDir.none;
  MotionState? _cand;
  MoveDir _candDir = MoveDir.none;
  double _candSince = 0;

  MotionSnapshot update(RobotPose pose, double? tiltDeg) {
    final t = pose.t;
    double? unwrappedHeading;
    if (pose.heading != null) {
      _unwrapped = _prevHeading == null ? pose.heading! : _unwrapped + wrapAngle(pose.heading! - _prevHeading!);
      _prevHeading = pose.heading;
      lastKnownHeading = pose.heading;
      unwrappedHeading = _unwrapped;
    }
    if (pose.position != null) {
      _win.add(_Sample(t, pose.position!, unwrappedHeading));
      _lastVisibleT = t;
    }
    while (_win.isNotEmpty && _win.first.t < t - _window) {
      _win.removeAt(0);
    }

    double speed = 0, yaw = 0;
    var vel = Offset.zero;
    if (_win.length >= 3 && _win.last.t - _win.first.t >= 0.25) {
      final ts = [for (final s in _win) s.t];
      vel = Offset(_slope(ts, [for (final s in _win) s.pos.dx]), _slope(ts, [for (final s in _win) s.pos.dy]));
      speed = vel.distance;
      final hs = [
        for (final s in _win)
          if (s.heading != null) s
      ];
      if (hs.length >= 3) yaw = radToDeg(_slope([for (final s in hs) s.t], [for (final s in hs) s.heading!]));
    }

    Offset? smoothed;
    if (_win.isNotEmpty) {
      final last = _win.sublist(math.max(0, _win.length - 4));
      smoothed = last.map((s) => s.pos).reduce((a, b) => a + b) / last.length.toDouble();
    }

    // Noise-tolerant "last moved" time.
    if (smoothed != null) {
      _lastMoveT ??= t;
      if (_anchorPos == null || (smoothed - _anchorPos!).distance >= 0.03) {
        if (_anchorPos != null) _lastMoveT = t;
        _anchorPos = smoothed;
      }
    }
    if (unwrappedHeading != null) {
      if (_anchorHeading == null || radToDeg((unwrappedHeading - _anchorHeading!).abs()) >= 8) {
        if (_anchorHeading != null) _lastMoveT = t;
        _anchorHeading = unwrappedHeading;
      }
    }

    // Raw classification.
    final tiltAbs = tiltDeg?.abs();
    final visible = t - _lastVisibleT <= 0.5;
    MotionState raw;
    var rawDir = MoveDir.none;
    MoveDir linearDir() {
      final h = pose.heading ?? lastKnownHeading;
      if (h == null) return MoveDir.none;
      final along = vel.dx * math.cos(h) + vel.dy * math.sin(h);
      return along >= 0 ? MoveDir.forward : MoveDir.backward;
    }

    if (tiltAbs != null && tiltAbs >= settings.fallAngleDeg) {
      raw = MotionState.fallen;
    } else if (tiltAbs != null && tiltAbs >= settings.recoverAngleDeg) {
      raw = MotionState.recovering;
      if (visible && speed >= settings.moveSpeedMps) rawDir = linearDir();
    } else if (!visible) {
      raw = MotionState.unknown;
    } else if (yaw.abs() >= settings.turnRateDps && speed < 0.15) {
      raw = MotionState.turning;
      rawDir = yaw > 0 ? MoveDir.left : MoveDir.right;
    } else if (speed >= settings.moveSpeedMps) {
      raw = MotionState.moving;
      rawDir = linearDir();
    } else {
      raw = MotionState.staticBalance;
    }

    // Debounce (a fall is reported immediately).
    if (raw == MotionState.fallen) {
      _state = raw;
      _dir = MoveDir.none;
      _cand = null;
    } else if (raw == _state) {
      _dir = rawDir;
      _cand = null;
    } else {
      if (_cand != raw || _candDir != rawDir) {
        _cand = raw;
        _candDir = rawDir;
        _candSince = t;
      }
      if (t - _candSince >= _debounce) {
        _state = raw;
        _dir = rawDir;
        _cand = null;
      }
    }

    return MotionSnapshot(
      state: _state,
      dir: _dir,
      speed: speed,
      yawRateDps: yaw,
      position: smoothed,
      heading: pose.heading ?? lastKnownHeading,
      stillSince: _lastMoveT,
    );
  }

  static double _slope(List<double> x, List<double> y) {
    final n = x.length;
    final mx = x.reduce((a, b) => a + b) / n;
    final my = y.reduce((a, b) => a + b) / n;
    double num = 0, den = 0;
    for (var i = 0; i < n; i++) {
      num += (x[i] - mx) * (y[i] - my);
      den += (x[i] - mx) * (x[i] - mx);
    }
    return den == 0 ? 0 : num / den;
  }
}
