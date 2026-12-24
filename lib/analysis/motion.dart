import 'dart:math' as math;
import 'dart:ui' show Offset;

import '../models/calibration.dart';
import '../models/settings.dart';
import '../vision/qr_geometry.dart';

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
      'box_drop' => 'KUTU DÜŞTÜ',
      'charge_start' => 'ŞARJ BAŞLADI',
      'latched' => 'İSTASYONA KENETLENDİ',
      'dock_request' => 'OTONOM YERLEŞME KOMUTU GÖNDERİLDİ',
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

/// Robot state measured by the phone camera for one frame (side view, QR codes).
class RobotPose {
  const RobotPose({
    required this.t,
    this.robotCorners,
    this.stationCorners,
    this.position,
    this.heading,
    this.tiltDeg,
    this.boxPos,
  });

  /// Seconds since the test started.
  final double t;

  /// Normalised corners of the robot / station codes (for the overlay).
  final List<Offset>? robotCorners, stationCorners;

  /// Robot position along the floor in metres from the station code (y is always 0 in
  /// the side view: motion towards or away from the camera is not measured).
  final Offset? position;

  /// Direction of the robot's front: 0 = image-right, π = image-left.
  final double? heading;

  /// Tilt measured from the rotation of the robot code, degrees.
  final double? tiltDeg;

  /// Position of the medicine box (not tracked yet).
  final Offset? boxPos;

  bool get visible => position != null;
  bool get stationVisible => stationCorners != null;

  Offset? get centerImg =>
      robotCorners == null ? null : robotCorners!.reduce((a, b) => a + b) / robotCorners!.length.toDouble();

  /// Builds the pose from the codes found in one frame.
  static RobotPose fromQr(double t, Map<QrRole, QrSighting> found, Calibration c, ScaleFilter scale) {
    final robot = found[QrRole.robot];
    final station = found[QrRole.station];
    final view = c.sideView;
    Offset? pos;
    double? tilt;
    if (robot != null) {
      // The remembered station position keeps the origin fixed through the whole test;
      // the live station code is used only when nothing was remembered.
      final stationPx = c.stationCenter != null
          ? Offset(c.stationCenter!.dx * robot.frame.width, c.stationCenter!.dy * robot.frame.height)
          : station?.center;
      final mpp = scale.update(view.scale(robot));
      // Without a station code the picture's left edge is the origin (distances still work).
      pos = Offset(view.positionM(robot, stationPx ?? Offset.zero, metresPerPx: mpp), 0);
      tilt = view.tiltDeg(robot, station: station);
    }
    return RobotPose(
      t: t,
      robotCorners: robot?.normalised,
      stationCorners: station?.normalised,
      position: pos,
      heading: robot == null ? null : view.heading,
      tiltDeg: tilt,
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

  /// Time of the last real movement (≥ 3 cm or ≥ 5°). When the robot is static this is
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
      if (_anchorHeading == null || radToDeg((unwrappedHeading - _anchorHeading!).abs()) >= 5) {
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
