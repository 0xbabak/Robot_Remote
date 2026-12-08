import 'dart:convert';

/// One status message received from the robot.
///
/// Wire format (preferred): one JSON object per line, e.g.
///   {"t":"tel","seq":17,"bat":82,"chg":1,"tilt":-2.4,"dist":143.5,"ir":2,"yaw":12.5,"mot":"fwd","box":1}
/// `bat`, `chg` and `tilt` are required by the specification. Motion is measured with
/// `dist` (distance sensor, cm), `yaw` (IMU heading, deg) and `ir` (38 kHz IR receiver(s)).
/// For very simple firmware `bat=82;chg=1;tilt=-2.4` or a bare `82,1,-2.4` are also accepted.
class Telemetry {
  Telemetry({
    required this.receivedAt,
    this.battery,
    this.voltage,
    this.charging = false,
    this.tilt,
    this.docked,
    this.boxPresent,
    this.seq,
    this.robotMillis,
    this.robotState,
    this.distanceCm,
    this.ir,
    this.yawDeg,
    this.motion,
  });

  final DateTime receivedAt;

  /// Battery level in percent (0-100).
  final double? battery;

  /// Battery voltage in volts.
  final double? voltage;

  /// True while the hardware charge circuit reports charging (CHG/STAT pin).
  final bool charging;

  /// Body tilt (pitch) in degrees, 0 = upright.
  final double? tilt;

  /// Optional: robot-side dock detection (contacts / IR).
  final bool? docked;

  /// Optional: robot-side load sensor for the medicine box.
  final bool? boxPresent;

  /// Echo of the app's ping sequence number, used for latency measurement.
  final int? seq;

  /// Robot uptime in milliseconds.
  final int? robotMillis;

  /// Free text state reported by the robot (e.g. "balancing").
  final String? robotState;

  /// Distance sensor reading in cm (front sensor facing a wall or the station).
  final double? distanceCm;

  /// 38 kHz IR receiver state: 0 = no beacon, bitmask 1 = left, 2 = centre, 4 = right.
  final int? ir;

  /// Heading from the IMU gyro (integrated), degrees, counter-clockwise positive.
  final double? yawDeg;

  /// Motion the robot is executing: idle, fwd, back, left, right (from the glove command).
  final String? motion;

  bool get irSeen => (ir ?? 0) != 0;
  bool get irCentered => ((ir ?? 0) & 2) != 0;

  String get irText {
    final v = ir;
    if (v == null) return '—';
    if (v == 0) return 'Yok';
    return [if (v & 1 != 0) 'Sol', if (v & 2 != 0) 'Orta', if (v & 4 != 0) 'Sağ'].join('+');
  }

  static Telemetry? tryParse(String raw, DateTime now) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('{')) {
      try {
        final obj = jsonDecode(s);
        if (obj is! Map) return null;
        final type = obj['t'] ?? obj['type'];
        if (type != null && type != 'tel' && type != 'telemetry') return null;
        return fromMap(obj.cast<String, dynamic>(), now);
      } catch (_) {
        return null;
      }
    }
    return _parsePlain(s, now);
  }

  static Telemetry? fromMap(Map<String, dynamic> m, DateTime now) {
    final bat = _num(m['bat'] ?? m['battery'] ?? m['soc']);
    final tilt = _num(m['tilt'] ?? m['pitch'] ?? m['angle']);
    final chgRaw = m['chg'] ?? m['charging'] ?? m['chrg'];
    if (bat == null && tilt == null && chgRaw == null) return null;
    return Telemetry(
      receivedAt: now,
      battery: bat,
      voltage: _num(m['v'] ?? m['volt'] ?? m['voltage']),
      charging: _bool(chgRaw) ?? false,
      tilt: tilt,
      docked: _bool(m['dock'] ?? m['docked']),
      boxPresent: _bool(m['box'] ?? m['load']),
      seq: _num(m['seq'])?.toInt(),
      robotMillis: _num(m['ms'])?.toInt(),
      robotState: m['state']?.toString(),
      distanceCm: _num(m['dist'] ?? m['d'] ?? m['distance']),
      ir: _irValue(m['ir']),
      yawDeg: _num(m['yaw'] ?? m['heading']),
      motion: m['mot']?.toString() ?? m['motion']?.toString(),
    );
  }

  static Telemetry? _parsePlain(String s, DateTime now) {
    final tokens = s.split(RegExp(r'[,;\s]+')).where((e) => e.isNotEmpty).toList();
    final map = <String, dynamic>{};
    final bare = <String>[];
    for (final tok in tokens) {
      final kv = tok.split(RegExp(r'[:=]'));
      if (kv.length == 2) {
        map[kv[0].toLowerCase()] = kv[1];
      } else {
        bare.add(tok);
      }
    }
    if (map.isEmpty && bare.length >= 3) {
      map['bat'] = bare[0];
      map['chg'] = bare[1];
      map['tilt'] = bare[2];
    }
    if (map.isEmpty) return null;
    return fromMap(map, now);
  }

  static int? _irValue(dynamic v) {
    if (v == null) return null;
    if (v is bool) return v ? 2 : 0;
    final n = _num(v);
    return n?.toInt();
  }

  static double? _num(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.isFinite ? v.toDouble() : null;
    final d = double.tryParse(v.toString());
    return (d != null && d.isFinite) ? d : null;
  }

  static bool? _bool(dynamic v) {
    if (v == null) return null;
    if (v is bool) return v;
    if (v is num) return v != 0;
    final s = v.toString().toLowerCase();
    if (const ['1', 'true', 'on', 'yes', 'chg'].contains(s)) return true;
    if (const ['0', 'false', 'off', 'no'].contains(s)) return false;
    return null;
  }

  Map<String, dynamic> toLogJson(double tSeconds) => {
        't': _r3(tSeconds),
        if (battery != null) 'bat': _r3(battery!),
        if (voltage != null) 'v': _r3(voltage!),
        'chg': charging,
        if (tilt != null) 'tilt': _r3(tilt!),
        if (docked != null) 'dock': docked,
        if (boxPresent != null) 'box': boxPresent,
        if (distanceCm != null) 'dist': _r3(distanceCm!),
        if (ir != null) 'ir': ir,
        if (yawDeg != null) 'yaw': _r3(yawDeg!),
        if (motion != null) 'mot': motion,
      };
}

double _r3(double x) => (x * 1000).roundToDouble() / 1000;
