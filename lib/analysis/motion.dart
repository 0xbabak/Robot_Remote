import '../models/settings.dart';
import '../models/telemetry.dart';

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

double wrapDeg(double a) {
  while (a > 180) {
    a -= 360;
  }
  while (a < -180) {
    a += 360;
  }
  return a;
}

class MotionSnapshot {
  const MotionSnapshot({
    this.state = MotionState.unknown,
    this.dir = MoveDir.none,
    this.speedCmps = 0,
    this.yawRateDps = 0,
    this.distanceCm,
    this.yawDeg,
    this.distanceStepCm = 0,
    this.distanceJump = false,
    this.stillSince,
  });

  final MotionState state;
  final MoveDir dir;

  /// Signed speed along the robot axis, cm/s (positive = forward).
  final double speedCmps;
  final double yawRateDps;
  final double? distanceCm;
  final double? yawDeg;

  /// Signed forward travel since the previous sample, cm (0 if not measurable).
  final double distanceStepCm;

  /// True when the distance reading jumped (new target after a turn, or a glitch).
  final bool distanceJump;

  /// Time of the last real change in distance (≥ 2 cm) or yaw (≥ 3°): when the robot
  /// is static, this is the moment it actually stopped (the speed window lags behind).
  final double? stillSince;
}

class _S {
  _S(this.t, this.d, this.yaw);
  final double t;
  final double? d; // forward-positive travel coordinate (cm)
  final double? yaw; // unwrapped
}

/// Derives the robot's motion from its sensor telemetry:
/// * distance sensor (cm) → forward/backward motion and travelled distance,
/// * IMU yaw → turning left/right and turn angle,
/// * tilt → recovering / fallen,
/// * the robot's own `mot` field is used only when no sensor data is available.
class MotionAnalyzer {
  MotionAnalyzer(this.settings);

  final AppSettings settings;
  static const _window = 1.6;

  final _win = <_S>[];
  double? _prevDist, _prevYaw;
  double _travel = 0; // accumulated forward-positive travel, cm
  double _yawUnwrapped = 0;
  double? _anchorTravel, _anchorYaw;
  double _lastMoveT = 0;

  MotionSnapshot update(double t, Telemetry tel) {
    var step = 0.0;
    var jump = false;
    double? coord;
    if (tel.distanceCm != null) {
      final d = tel.distanceCm!;
      if (_prevDist != null) {
        final delta = d - _prevDist!;
        if (delta.abs() > settings.maxDistanceJumpCm) {
          jump = true;
          _win.clear(); // new reference surface: restart the speed estimate
        } else {
          // Sensor looking forward: the reading falls as the robot drives forward.
          step = settings.sensorFacesFront ? -delta : delta;
          _travel += step;
        }
      }
      _prevDist = d;
      coord = _travel;
    }
    double? yawU;
    if (tel.yawDeg != null) {
      _yawUnwrapped = _prevYaw == null ? tel.yawDeg! : _yawUnwrapped + wrapDeg(tel.yawDeg! - _prevYaw!);
      _prevYaw = tel.yawDeg;
      yawU = _yawUnwrapped;
    }
    // Noise-tolerant "last moved" time.
    if (jump) _anchorTravel = coord;
    if (coord != null) {
      if (_anchorTravel == null || (coord - _anchorTravel!).abs() >= 2) {
        if (_anchorTravel != null) _lastMoveT = t;
        _anchorTravel = coord;
      }
    }
    if (yawU != null) {
      if (_anchorYaw == null || (yawU - _anchorYaw!).abs() >= 3) {
        if (_anchorYaw != null) _lastMoveT = t;
        _anchorYaw = yawU;
      }
    }
    if (_win.isEmpty && _lastMoveT == 0) _lastMoveT = t;

    _win.add(_S(t, coord, yawU));
    while (_win.isNotEmpty && _win.first.t < t - _window) {
      _win.removeAt(0);
    }

    final ds = [for (final s in _win) if (s.d != null) s];
    final ys = [for (final s in _win) if (s.yaw != null) s];
    double? speed, yawRate;
    if (ds.length >= 2 && ds.last.t - ds.first.t >= 0.3) {
      speed = _slope([for (final s in ds) s.t], [for (final s in ds) s.d!]);
    }
    if (ys.length >= 2 && ys.last.t - ys.first.t >= 0.3) {
      yawRate = _slope([for (final s in ys) s.t], [for (final s in ys) s.yaw!]);
    }

    final tilt = tel.tilt?.abs();
    MotionState state;
    var dir = MoveDir.none;
    if (tilt != null && tilt >= settings.fallAngleDeg) {
      state = MotionState.fallen;
    } else if (yawRate != null && yawRate.abs() >= settings.turnRateDps) {
      state = MotionState.turning;
      dir = yawRate > 0 ? MoveDir.left : MoveDir.right;
    } else if (speed != null && speed.abs() >= settings.moveSpeedCmps) {
      state = MotionState.moving;
      dir = speed > 0 ? MoveDir.forward : MoveDir.backward;
    } else if (speed != null || yawRate != null) {
      state = MotionState.staticBalance;
    } else {
      // No sensor-based estimate yet: fall back to what the robot reports.
      final fromRobot = _fromRobot(tel.motion);
      state = fromRobot.$1;
      dir = fromRobot.$2;
    }
    if (tilt != null && tilt >= settings.recoverAngleDeg && state != MotionState.fallen) {
      state = MotionState.recovering;
    }

    return MotionSnapshot(
      state: state,
      dir: dir,
      speedCmps: speed ?? 0,
      yawRateDps: yawRate ?? 0,
      distanceCm: tel.distanceCm,
      yawDeg: tel.yawDeg,
      distanceStepCm: step,
      distanceJump: jump,
      stillSince: _lastMoveT,
    );
  }

  static (MotionState, MoveDir) _fromRobot(String? m) => switch (m?.toLowerCase()) {
        'fwd' || 'forward' || 'ileri' => (MotionState.moving, MoveDir.forward),
        'back' || 'backward' || 'geri' => (MotionState.moving, MoveDir.backward),
        'left' || 'sol' => (MotionState.turning, MoveDir.left),
        'right' || 'sag' || 'sağ' => (MotionState.turning, MoveDir.right),
        'idle' || 'stop' || 'dur' => (MotionState.staticBalance, MoveDir.none),
        _ => (MotionState.unknown, MoveDir.none),
      };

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
