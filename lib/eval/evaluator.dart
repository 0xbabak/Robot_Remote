import 'dart:math' as math;
import 'dart:ui' show Offset;

import '../analysis/motion.dart';
import '../models/settings.dart';
import '../models/task.dart';
import '../models/telemetry.dart';

/// Fixed limits taken from the specification (sections 4.3, 5.2, 5.3 and 8).
class Spec {
  static const staticBalanceS = 30.0;
  static const minDistanceM = 0.8;
  static const maxDistanceM = 1.2;
  static const minTurnDeg = 60.0;
  static const maxTurnDeg = 120.0;
  static const chargeDeadlineS = 5.0;
  static const maxLinkGapS = 2.0;
  static const integratedWaitS = 5.0;
  static const integratedMinPathM = 0.8;
  static const staticMaxDriftM = 0.20;
  static const stopHoldS = 2.0;
  static const afterChargeHoldS = 2.0;
  static const boxMissingS = 1.5;
  static const boxSeparationM = 0.35;
  static const settledTiltRangeDeg = 3.0;
  static const minVisibility = 60.0;

  /// The robot counts as latched after standing still at the charging position this long.
  static const latchHoldS = 2.0;

  /// Bütünleşik görev: the robot must move at least this far before latching.
  static const integratedMinMoveM = 0.30;
}

class Criterion {
  const Criterion(this.label, this.passed, this.detail, {this.required = true});
  final String label;
  final bool passed;
  final String detail;

  /// Informational criteria are reported but do not affect the verdict.
  final bool required;

  Map<String, dynamic> toJson() => {'label': label, 'passed': passed, 'detail': detail, 'required': required};

  factory Criterion.fromJson(Map<String, dynamic> j) =>
      Criterion(j['label'] as String, j['passed'] as bool, j['detail'] as String, required: j['required'] as bool? ?? true);
}

class EvalResult {
  const EvalResult(this.criteria, this.metrics);
  final List<Criterion> criteria;
  final List<MapEntry<String, String>> metrics;
  bool get passed => criteria.where((c) => c.required).every((c) => c.passed);
}

class _Period {
  _Period(this.start, this.end);
  final double start, end;
}

/// Collects evidence for one test and decides pass/fail.
///
/// Motion, direction, distance, final position, station position and tilt come from the
/// phone camera ([addPose], QR code on the robot's side); the robot supplies charging
/// status and battery level, and its own tilt as a fallback when the code is not
/// visible ([addTelemetry]). Pure Dart, unit-tested with synthetic data.
class TaskEvaluator {
  TaskEvaluator({
    required this.task,
    required this.settings,
    this.expected,
    this.stationFloor,
    this.boxMarkerConfigured = false,
    this.headingMarkersConfigured = false,
  });

  final TaskType task;
  final AppSettings settings;

  /// Şarj etme and Bütünleşik görev are judged by the camera alone: no data from the robot.
  bool get cameraOnly => task == TaskType.charging || task == TaskType.integrated;
  final ExpectedMove? expected;
  final Offset? stationFloor;
  final bool boxMarkerConfigured;
  final bool headingMarkersConfigured;

  // ---- Camera evidence ----
  int frames = 0, visibleFrames = 0;
  Offset? startPos, lastPos, _odoAnchor;
  double pathM = 0;
  double? startHeading, _lastHeading;
  double headingChangeRad = 0;
  double? firstMoveT, stationarySince;
  double _lastStaticBoundary = 0;
  final _staticPeriods = <_Period>[];
  final dirTime = <MoveDir, double>{for (final d in MoveDir.values) d: 0};
  MotionState lastState = MotionState.unknown;
  MoveDir lastDir = MoveDir.none;
  double _lastSampleT = 0;
  double? _zoneEnterT, atStationStillSince;
  bool inStationZone = false;

  /// When the robot settled at the charging position (camera), and the position error then.
  double? latchT;
  double? latchErrorM;

  // ---- Robot telemetry: charging, tilt, battery ----
  int telemetryCount = 0;
  double maxAbsTilt = 0;
  double? fallT;
  bool? chargingAtStart;
  bool _lastCharging = false;
  double? chargeStartT, dockT;
  Offset? posAtCharge;
  bool? inZoneAtCharge;
  double? tiltAtCharge, tiltRangeAtCharge;
  double? batteryStart, batteryAtCharge, batteryLast;
  final _recentTilt = <MapEntry<double, double>>[];

  // ---- Box (camera) ----
  double? _boxMissingSince, _boxFarSince;
  double? boxDropT;
  String? boxDropReason;
  int boxSeenFrames = 0;

  /// Timestamped event log (state changes, charge start, box drop) for the record.
  final events = <Map<String, dynamic>>[];

  void addPose(RobotPose pose, MotionSnapshot m) {
    final t = pose.t;
    if (pose.tiltDeg != null) {
      _lastCameraTiltT = t;
      _tiltSample(t, pose.tiltDeg!);
    }
    final dt = (t - _lastSampleT).clamp(0.0, 0.5);
    _lastSampleT = t;
    frames++;
    final pos = m.position;
    if (pose.visible && pos != null) {
      visibleFrames++;
      startPos ??= pos;
      lastPos = pos;
      if (_odoAnchor == null) {
        _odoAnchor = pos;
      } else {
        final d = (pos - _odoAnchor!).distance;
        if (d >= 0.02) {
          pathM += d;
          _odoAnchor = pos;
        }
      }
    }
    if (pose.heading != null) {
      startHeading ??= pose.heading;
      if (_lastHeading != null) headingChangeRad += wrapAngle(pose.heading! - _lastHeading!);
      _lastHeading = pose.heading;
    }

    final s = m.state;
    if (s == MotionState.moving || s == MotionState.turning) {
      firstMoveT ??= t;
      dirTime[m.dir] = dirTime[m.dir]! + dt;
      _closeStatic(t);
    } else if (s == MotionState.staticBalance) {
      // Backdate to the moment the robot actually stopped.
      stationarySince ??= math.max(math.min(m.stillSince ?? t, t), _lastStaticBoundary);
    } else if (s == MotionState.fallen) {
      _closeStatic(t);
    }
    if (s != lastState || m.dir != lastDir) {
      events.add({'t': _r(t), 'state': s.name, 'dir': m.dir.name});
      lastState = s;
      lastDir = m.dir;
    }

    // Station zone (camera).
    if (stationFloor != null && pos != null) {
      inStationZone = (pos - stationFloor!).distance <= settings.stationRadiusM;
      if (inStationZone) {
        _zoneEnterT ??= t;
        if (s != MotionState.moving && s != MotionState.turning) {
          atStationStillSince ??= math.max(_zoneEnterT!, math.min(m.stillSince ?? t, t));
        } else {
          atStationStillSince = null;
        }
      } else {
        _zoneEnterT = null;
        atStationStillSince = null;
      }
      // Only a latch after the robot has driven there counts (not one it started on).
      if (latchT == null &&
          firstMoveT != null &&
          atStationStillSince != null &&
          atStationStillSince! >= firstMoveT! - 0.5 &&
          t - atStationStillSince! >= Spec.latchHoldS) {
        latchT = atStationStillSince;
        latchErrorM = (pos - stationFloor!).distance;
        events.add({'t': _r(latchT!), 'event': 'latched'});
      }
    }

    // Box (camera): missing while the robot is visible, or separated from the robot.
    if (boxMarkerConfigured && pose.boxPos != null) boxSeenFrames++;
    if (boxMarkerConfigured && boxDropT == null && pose.visible) {
      if (pose.boxPos == null) {
        _boxMissingSince ??= t;
        if (t - _boxMissingSince! >= Spec.boxMissingS) _dropBox(_boxMissingSince!, 'Kutu kameradan kayboldu');
      } else {
        _boxMissingSince = null;
        final sep = (pose.boxPos! - pose.position!).distance;
        if (sep > Spec.boxSeparationM) {
          _boxFarSince ??= t;
          if (t - _boxFarSince! >= 0.7) _dropBox(_boxFarSince!, 'Kutu robottan ${sep.toStringAsFixed(2)} m ayrıldı');
        } else {
          _boxFarSince = null;
        }
      }
    }
  }

  double? _lastCameraTiltT;
  int tiltSamples = 0;

  void _tiltSample(double t, double tilt) {
    tiltSamples++;
    lastTilt = tilt;
    final a = tilt.abs();
    maxAbsTilt = math.max(maxAbsTilt, a);
    if (a >= settings.fallAngleDeg) fallT ??= t;
    _recentTilt.add(MapEntry(t, tilt));
    _recentTilt.removeWhere((e) => e.key < t - 3);
  }

  double? lastTilt;

  void addTelemetry(double t, Telemetry tel) {
    if (cameraOnly) return; // judged by the camera only
    telemetryCount++;
    // The robot's own tilt is used only while the camera cannot read the robot code.
    final cameraTiltFresh = _lastCameraTiltT != null && t - _lastCameraTiltT! <= 1.0;
    if (tel.tilt != null && !cameraTiltFresh) _tiltSample(t, tel.tilt!);
    if (tel.battery != null) {
      batteryStart ??= tel.battery;
      batteryLast = tel.battery;
    }
    chargingAtStart ??= tel.charging;
    if (tel.charging && !_lastCharging && chargingAtStart == false && chargeStartT == null) {
      chargeStartT = t;
      // Docking moment (camera): start of the still period inside the station zone;
      // without a marked station, the start of the current still period.
      dockT = atStationStillSince ?? stationarySince ?? t;
      posAtCharge = lastPos;
      inZoneAtCharge = stationFloor == null ? null : inStationZone;
      tiltAtCharge = lastTilt ?? tel.tilt;
      if (_recentTilt.length >= 2) {
        final v = _recentTilt.map((e) => e.value);
        tiltRangeAtCharge = v.reduce(math.max) - v.reduce(math.min);
      }
      batteryAtCharge = tel.battery;
      events.add({'t': _r(t), 'event': 'charge_start'});
    }
    _lastCharging = tel.charging;
  }

  void _dropBox(double t, String reason) {
    boxDropT = t;
    boxDropReason = reason;
    events.add({'t': _r(t), 'event': 'box_drop', 'reason': reason});
  }

  void _closeStatic(double t) {
    if (stationarySince != null) {
      _staticPeriods.add(_Period(stationarySince!, t));
      _lastStaticBoundary = t;
      stationarySince = null;
    }
  }

  bool get _moved => pathM >= 0.3 || radToDeg(headingChangeRad).abs() >= 45;

  /// Returns a reason when the test should end by itself, otherwise null.
  String? autoFinishReason(double t) {
    if (fallT != null) return 'Robot devrildi';
    if (t >= task.timeoutS) return 'Süre sınırı (${task.timeoutS.toInt()} sn) doldu';
    switch (task) {
      case TaskType.staticBalance:
        if (t >= Spec.staticBalanceS) return '30 sn tamamlandı';
      case TaskType.direction:
        if (_moved && stationarySince != null && t - stationarySince! >= Spec.stopHoldS) return 'Robot durdu';
      case TaskType.charging:
      case TaskType.integrated:
        if (latchT != null) return 'Robot istasyona kenetlendi';
    }
    return null;
  }

  double longestStatic(double t, {double? before}) {
    final limit = before ?? t;
    var best = 0.0;
    for (final p in _staticPeriods) {
      final end = math.min(p.end, limit);
      if (end > p.start) best = math.max(best, end - p.start);
    }
    if (stationarySince != null && limit > stationarySince!) best = math.max(best, limit - stationarySince!);
    return best;
  }

  /// Longest balance (still) period that started after the robot first moved.
  double longestStaticAfterMove(double t, {double? before}) {
    final from = firstMoveT;
    if (from == null) return 0;
    final limit = before ?? t;
    var best = 0.0;
    for (final p in _staticPeriods) {
      if (p.start < from) continue;
      final end = math.min(p.end, limit);
      if (end > p.start) best = math.max(best, end - p.start);
    }
    if (stationarySince != null && stationarySince! >= from && limit > stationarySince!) {
      best = math.max(best, limit - stationarySince!);
    }
    return best;
  }

  double? get netDistanceM => (startPos != null && lastPos != null) ? (lastPos! - startPos!).distance : null;

  /// Short live values for the test screen.
  List<MapEntry<String, String>> liveMetrics(double t) {
    final net = netDistanceM;
    String m(double? v) => v == null ? '—' : '${v.toStringAsFixed(2)} m';
    final latch = latchT == null
        ? (atStationStillSince != null ? 'oturuyor…' : 'bekleniyor')
        : '${latchT!.toStringAsFixed(1)}. sn';
    final station = stationFloor == null
        ? 'kaydedilmedi'
        : (lastPos == null ? '—' : '${((lastPos! - stationFloor!).distance * 100).toStringAsFixed(0)} cm');
    return switch (task) {
      TaskType.staticBalance => [
          MapEntry('Kalan süre', '${math.max(0, Spec.staticBalanceS - t).toStringAsFixed(1)} sn'),
          MapEntry('Kayma', m(net)),
          MapEntry('En büyük eğim', '${maxAbsTilt.toStringAsFixed(1)}°'),
        ],
      TaskType.direction => (expected?.isTurn ?? false)
          ? [MapEntry('Dönüş', '${radToDeg(headingChangeRad).toStringAsFixed(0)}°')]
          : [MapEntry('Kat edilen', m(net)), MapEntry('Yol', m(pathM))],
      TaskType.charging => [
          MapEntry('Şarj konumuna uzaklık', station),
          MapEntry('Kenetlenme', latch),
          MapEntry('En büyük eğim', '${maxAbsTilt.toStringAsFixed(1)}°'),
        ],
      TaskType.integrated => [
          MapEntry('Yol', m(pathM)),
          MapEntry('En uzun denge', '${longestStaticAfterMove(t).toStringAsFixed(1)} sn'),
          MapEntry('Şarj konumuna uzaklık', station),
          MapEntry('Kenetlenme', latch),
        ],
    };
  }

  EvalResult finish(double t, {required double maxLinkGapS, required bool linkLostAtEnd}) {
    _closeStatic(t);
    final c = <Criterion>[];
    final net = netDistanceM;
    final visPct = frames == 0 ? 0.0 : visibleFrames * 100 / frames;

    Criterion noFall() => Criterion(
          'Devrilme yok',
          fallT == null && tiltSamples > 0,
          tiltSamples == 0
              ? 'Eğim ölçülemedi'
              : (fallT == null
                  ? 'En büyük eğim ${maxAbsTilt.toStringAsFixed(1)}° (sınır ${settings.fallAngleDeg.toStringAsFixed(0)}°)'
                  : '${fallT!.toStringAsFixed(1)}. saniyede devrildi'),
        );
    Criterion link() => Criterion(
          'Kablosuz iletişim (1 Hz, kesinti ≤ 2 sn)',
          telemetryCount > 0 && maxLinkGapS <= Spec.maxLinkGapS && !linkLostAtEnd,
          telemetryCount == 0
              ? 'Robottan veri alınamadı'
              : 'En uzun kesinti ${maxLinkGapS.toStringAsFixed(2)} sn · $telemetryCount mesaj',
        );
    Criterion camera() => Criterion(
          'Robot QR kodu kamerada izlendi',
          visPct >= Spec.minVisibility,
          'Karelerin %${visPct.toStringAsFixed(0)}’inde görüldü',
        );

    switch (task) {
      case TaskType.staticBalance:
        final balanced = fallT ?? t;
        c.add(Criterion('30 sn dengede kalma', balanced >= Spec.staticBalanceS - 0.05,
            'Dengede kalınan süre ${balanced.toStringAsFixed(1)} sn'));
        c.add(Criterion('Yerinde kalma (son konum)', net != null && net <= Spec.staticMaxDriftM,
            net == null ? 'Konum ölçülemedi' : 'Başlangıca uzaklık ${net.toStringAsFixed(2)} m (≤ ${Spec.staticMaxDriftM} m)'));
        c.add(noFall());
        c.add(link());
        c.add(camera());

      case TaskType.direction:
        final exp = expected ?? ExpectedMove.forward;
        if (exp.isTurn) {
          final deg = radToDeg(headingChangeRad);
          final measured = deg.abs() < 20 ? null : (deg > 0 ? ExpectedMove.left : ExpectedMove.right);
          c.add(Criterion('Doğru yön (${exp.label})', headingMarkersConfigured && measured == exp,
              !headingMarkersConfigured ? 'Dönüş ölçümü henüz yok (yan QR kodu dönüşte görünmez)' : 'Ölçülen: ${measured?.label ?? 'dönüş yok'}'));
          c.add(Criterion('Dönüş açısı (${Spec.minTurnDeg.toInt()}–${Spec.maxTurnDeg.toInt()}°)',
              deg.abs() >= Spec.minTurnDeg && deg.abs() <= Spec.maxTurnDeg, '${deg.abs().toStringAsFixed(0)}°'));
        } else {
          final measured = _measuredLinearDir();
          c.add(Criterion('Doğru yön (${exp.label})', measured == exp,
              measured == null ? 'Yön belirlenemedi' : 'Ölçülen: ${measured.label}'));
          c.add(Criterion(
            'Kat edilen mesafe (0,8–1,2 m)',
            net != null && net >= Spec.minDistanceM && net <= Spec.maxDistanceM,
            net == null ? 'Konum ölçülemedi' : '${net.toStringAsFixed(2)} m (yol ${pathM.toStringAsFixed(2)} m)',
          ));
        }
        c.add(noFall());
        c.add(link());
        c.add(camera());

      case TaskType.charging:
        _latchCriteria(c);
        c.add(noFall());
        c.add(camera());

      case TaskType.integrated:
        c.add(Criterion(
          'Hareket etti (≥ ${(Spec.integratedMinMoveM * 100).toInt()} cm)',
          pathM >= Spec.integratedMinMoveM,
          'Toplam yol ${pathM.toStringAsFixed(2)} m',
        ));
        final wait = longestStaticAfterMove(t, before: latchT);
        c.add(Criterion('Dengede bekleme (≥ ${Spec.integratedWaitS.toInt()} sn)', wait >= Spec.integratedWaitS - 0.05,
            'Hareketten sonra en uzun denge ${wait.toStringAsFixed(1)} sn'));
        _latchCriteria(c);
        c.add(noFall());
        c.add(camera());
    }

    final m = <MapEntry<String, String>>[
      MapEntry('Test süresi', '${t.toStringAsFixed(2)} sn'),
      if (net != null) MapEntry('Net yer değiştirme', '${net.toStringAsFixed(3)} m'),
      MapEntry('Toplam yol', '${pathM.toStringAsFixed(3)} m'),
      if (startHeading != null) MapEntry('Toplam dönüş', '${radToDeg(headingChangeRad).toStringAsFixed(1)}°'),
      if (startPos != null) MapEntry('Başlangıç konumu', _fmtPos(startPos!)),
      if (lastPos != null) MapEntry('Son konum', _fmtPos(lastPos!)),
      if (stationFloor != null && lastPos != null)
        MapEntry('Son konumun istasyona uzaklığı', '${(lastPos! - stationFloor!).distance.toStringAsFixed(3)} m'),
      MapEntry('En büyük eğim', '${maxAbsTilt.toStringAsFixed(1)}°'),
      if (firstMoveT != null) MapEntry('İlk hareket', '${firstMoveT!.toStringAsFixed(2)}. sn'),
      if (dockT != null) MapEntry('Yerleşme anı (kamera)', '${dockT!.toStringAsFixed(2)}. sn'),
      if (latchT != null) MapEntry('Kenetlenme anı (kamera)', '${latchT!.toStringAsFixed(2)}. sn'),
      if (latchErrorM != null) MapEntry('Kenetlenme konum hatası', '${(latchErrorM! * 100).toStringAsFixed(1)} cm'),
      if (chargeStartT != null) MapEntry('Şarj başlangıcı', '${chargeStartT!.toStringAsFixed(2)}. sn'),
      if (tiltAtCharge != null) MapEntry('Yerleşmede eğim', '${tiltAtCharge!.toStringAsFixed(1)}°'),
      if (batteryStart != null) MapEntry('Pil (başlangıç)', '%${batteryStart!.toStringAsFixed(0)}'),
      if (batteryAtCharge != null) MapEntry('Pil (şarj başında)', '%${batteryAtCharge!.toStringAsFixed(0)}'),
      if (batteryLast != null) MapEntry('Pil (bitiş)', '%${batteryLast!.toStringAsFixed(0)}'),
      if (!cameraOnly) MapEntry('Telemetri mesajı', '$telemetryCount'),
      if (!cameraOnly) MapEntry('En uzun bağlantı kesintisi', '${maxLinkGapS.toStringAsFixed(2)} sn'),
      if (cameraOnly) const MapEntry('Robot verisi', 'Kullanılmadı (yalnız kamera)'),
      MapEntry('Kamera izleme oranı', '%${visPct.toStringAsFixed(0)}'),
      if (dirTime.entries.any((e) => e.value > 0 && e.key != MoveDir.none))
        MapEntry(
            'Yön süreleri',
            dirTime.entries
                .where((e) => e.value > 0 && e.key != MoveDir.none)
                .map((e) => '${e.key.label} ${e.value.toStringAsFixed(1)} sn')
                .join(', ')),
    ];
    return EvalResult(c, m);
  }

  /// Camera-only docking check: the robot reaches the saved charging position and stays
  /// there, still, for [Spec.latchHoldS].
  void _latchCriteria(List<Criterion> c) {
    if (stationFloor == null) {
      c.add(const Criterion('İstasyona kenetlendi (kamera)', false, 'Kamera kurulumunda şarj konumu kaydedilmedi'));
      return;
    }
    final finalD = lastPos != null ? (lastPos! - stationFloor!).distance : null;
    c.add(Criterion(
      'İstasyona kenetlendi (kamera)',
      latchT != null,
      latchT != null
          ? '${latchT!.toStringAsFixed(1)}. saniyede, şarj konumuna ${(latchErrorM! * 100).toStringAsFixed(1)} cm '
              '(≤ ${(settings.stationRadiusM * 100).toStringAsFixed(0)} cm), ${Spec.latchHoldS.toInt()} sn sabit'
          : (finalD == null
              ? 'Robot görülmedi'
              : 'Son konum şarj konumuna ${(finalD * 100).toStringAsFixed(1)} cm; kenetlenme görülmedi'),
    ));
  }

  // Kept for a later version in which the robot reports the charge state.
  // ignore: unused_element
  void _chargeCriteria(List<Criterion> c) {
    c.add(Criterion('Test şarjsız başladı', chargingAtStart == false,
        chargingAtStart == null ? 'Şarj bilgisi alınamadı' : (chargingAtStart! ? 'Başlangıçta zaten şarj oluyordu' : 'Başlangıçta şarj yok')));
    if (stationFloor != null) {
      final d = posAtCharge != null ? (posAtCharge! - stationFloor!).distance : null;
      final finalD = lastPos != null ? (lastPos! - stationFloor!).distance : null;
      c.add(Criterion(
        'İstasyonda doğru konum (kamera)',
        (inZoneAtCharge ?? false) || (chargeStartT == null && finalD != null && finalD <= settings.stationRadiusM),
        d != null
            ? 'Şarj anında istasyona ${d.toStringAsFixed(2)} m (≤ ${settings.stationRadiusM.toStringAsFixed(2)} m)'
            : (finalD != null ? 'Son konum istasyona ${finalD.toStringAsFixed(2)} m' : 'Robot görülmedi'),
      ));
    } else {
      c.add(const Criterion('İstasyonda doğru konum (kamera)', false, 'Kamera kurulumunda şarj konumu kaydedilmedi'));
    }
    c.add(Criterion(
      'Yerleşme oturdu (eğim sabit)',
      tiltRangeAtCharge != null && tiltRangeAtCharge! <= Spec.settledTiltRangeDeg,
      tiltRangeAtCharge == null
          ? '—'
          : 'Şarj öncesi eğim değişimi ${tiltRangeAtCharge!.toStringAsFixed(1)}° (≤ ${Spec.settledTiltRangeDeg.toStringAsFixed(0)}°)',
    ));
    c.add(Criterion('Şarj başladı (robot CHG)', chargeStartT != null,
        chargeStartT == null ? 'Şarj sinyali gelmedi' : '${chargeStartT!.toStringAsFixed(2)}. saniyede'));
    final delay = (chargeStartT != null && dockT != null) ? chargeStartT! - dockT! : null;
    c.add(Criterion('Yerleşmeden sonra ≤ 5 sn içinde şarj', delay != null && delay <= Spec.chargeDeadlineS,
        delay == null ? '—' : 'Gecikme ${delay.toStringAsFixed(2)} sn'));
  }

  ExpectedMove? _measuredLinearDir() {
    if (startPos != null && lastPos != null && startHeading != null) {
      final d = lastPos! - startPos!;
      if (d.distance < 0.15) return null;
      final along = d.dx * math.cos(startHeading!) + d.dy * math.sin(startHeading!);
      return along >= 0 ? ExpectedMove.forward : ExpectedMove.backward;
    }
    final f = dirTime[MoveDir.forward]!, b = dirTime[MoveDir.backward]!;
    if (f == 0 && b == 0) return null;
    return f >= b ? ExpectedMove.forward : ExpectedMove.backward;
  }

  static String _fmtPos(Offset p) => 'x ${p.dx.toStringAsFixed(2)} m, y ${p.dy.toStringAsFixed(2)} m';
}

double _r(double x) => (x * 1000).roundToDouble() / 1000;
