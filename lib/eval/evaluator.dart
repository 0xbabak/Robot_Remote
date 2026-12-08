import 'dart:math' as math;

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
  static const stopHoldS = 2.0;
  static const afterChargeHoldS = 2.0;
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

/// Collects the robot's sensor telemetry during one test and decides pass/fail.
/// Pure Dart, so it is unit-tested with synthetic telemetry.
class TaskEvaluator {
  TaskEvaluator({required this.task, required this.settings, this.expected});

  final TaskType task;
  final AppSettings settings;
  final ExpectedMove? expected;

  int telemetryCount = 0;
  double _lastT = 0;

  // Motion (distance sensor + IMU yaw)
  bool hasDistance = false, hasYaw = false;
  double travelCm = 0; // signed, forward positive
  double pathCm = 0;
  double? _prevYaw;
  double yawChangeDeg = 0;
  double? firstMoveT, stationarySince;
  final _staticPeriods = <_Period>[];
  final dirTime = <MoveDir, double>{for (final d in MoveDir.values) d: 0};
  MotionState lastState = MotionState.unknown;
  MoveDir lastDir = MoveDir.none;

  // Balance
  double maxAbsTilt = 0;
  double? fallT;

  // Charging / station
  bool? chargingAtStart;
  bool _lastCharging = false;
  double? chargeStartT, dockT, atStationStillSince, irSeenT, _atStationSince;
  bool irReported = false, stationSignalSeen = false;
  bool? atStationAtCharge, irCenteredAtCharge;
  double? distAtCharge, tiltAtCharge;
  double? batteryStart, batteryLast;

  // Box
  bool boxReported = false;
  double? _boxMissingSince, boxDropT;

  /// State-change log for the report.
  final events = <Map<String, dynamic>>[];

  void add(double t, Telemetry tel, MotionSnapshot m) {
    final dt = (t - _lastT).clamp(0.0, 1.5);
    _lastT = t;
    telemetryCount++;

    // Tilt / fall
    if (tel.tilt != null) {
      maxAbsTilt = math.max(maxAbsTilt, tel.tilt!.abs());
      if (tel.tilt!.abs() >= settings.fallAngleDeg) fallT ??= t;
    }

    // Distance travelled (turn-induced changes of the reading are not travel).
    if (tel.distanceCm != null) hasDistance = true;
    if (m.state != MotionState.turning && !m.distanceJump) {
      travelCm += m.distanceStepCm;
      if (m.distanceStepCm.abs() >= 0.5) pathCm += m.distanceStepCm.abs();
    }
    if (tel.yawDeg != null) {
      hasYaw = true;
      if (_prevYaw != null) yawChangeDeg += wrapDeg(tel.yawDeg! - _prevYaw!);
      _prevYaw = tel.yawDeg;
    }

    // Motion state bookkeeping
    final s = m.state;
    if (s == MotionState.moving || s == MotionState.turning) {
      firstMoveT ??= t;
      dirTime[m.dir] = dirTime[m.dir]! + dt;
      _closeStatic(t);
    } else if (s == MotionState.staticBalance) {
      // Backdate to the moment the sensors stopped changing.
      stationarySince ??= math.max(math.min(m.stillSince ?? t, t), _lastStaticBoundary);
    } else if (s == MotionState.fallen) {
      _closeStatic(t);
    }
    if (s != lastState || m.dir != lastDir) {
      events.add({'t': _r(t), 'state': s.name, 'dir': m.dir.name});
      lastState = s;
      lastDir = m.dir;
    }

    // Station: distance sensor close to the station or robot-reported dock, IR beacon.
    final atStation = tel.docked == true || (tel.distanceCm != null && tel.distanceCm! <= settings.dockDistanceCm);
    if (tel.docked != null || tel.distanceCm != null) stationSignalSeen = true;
    if (tel.ir != null) irReported = true;
    if (tel.irSeen) irSeenT ??= t;
    if (atStation && s != MotionState.moving && s != MotionState.turning) {
      _atStationSince ??= t;
      atStationStillSince ??= math.max(_atStationSince!, math.min(m.stillSince ?? t, t));
    } else if (!atStation) {
      atStationStillSince = null;
      _atStationSince = null;
    }

    // Battery / charging
    if (tel.battery != null) {
      batteryStart ??= tel.battery;
      batteryLast = tel.battery;
    }
    chargingAtStart ??= tel.charging;
    if (tel.charging && !_lastCharging && chargingAtStart == false && chargeStartT == null) {
      chargeStartT = t;
      // Docking moment = start of the still period at the station.
      dockT = atStationStillSince ?? stationarySince ?? t;
      atStationAtCharge = atStation;
      irCenteredAtCharge = tel.ir == null ? null : tel.irCentered;
      distAtCharge = tel.distanceCm;
      tiltAtCharge = tel.tilt;
      events.add({'t': _r(t), 'event': 'charge_start'});
    }
    _lastCharging = tel.charging;

    // Box (robot load sensor)
    if (tel.boxPresent != null) {
      boxReported = true;
      if (tel.boxPresent == false && boxDropT == null) {
        _boxMissingSince ??= t;
        if (t - _boxMissingSince! >= 1.0) {
          boxDropT = _boxMissingSince;
          events.add({'t': _r(boxDropT!), 'event': 'box_drop'});
        }
      } else {
        _boxMissingSince = null;
      }
    }
  }

  double _lastStaticBoundary = 0;

  void _closeStatic(double t) {
    if (stationarySince != null) {
      _lastStaticBoundary = t;
      _staticPeriods.add(_Period(stationarySince!, t));
      stationarySince = null;
    }
  }

  bool get _moved => pathCm >= 30 || yawChangeDeg.abs() >= 45;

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
        if (chargeStartT != null && t - chargeStartT! >= Spec.afterChargeHoldS) return 'Şarj başladı';
      case TaskType.integrated:
        if (boxDropT != null) return 'Kutu düştü';
        if (chargeStartT != null && t - chargeStartT! >= Spec.afterChargeHoldS) return 'Şarj başladı';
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

  /// Short live values for the test screen.
  List<MapEntry<String, String>> liveMetrics(double t) {
    String cm(double v) => '${(v / 100).toStringAsFixed(2)} m';
    final charge = chargeStartT == null ? 'bekleniyor' : '${chargeStartT!.toStringAsFixed(1)}. sn';
    return switch (task) {
      TaskType.staticBalance => [
          MapEntry('Kalan süre', '${math.max(0, Spec.staticBalanceS - t).toStringAsFixed(1)} sn'),
          MapEntry('En büyük eğim', '${maxAbsTilt.toStringAsFixed(1)}°'),
        ],
      TaskType.direction => (expected?.isTurn ?? false)
          ? [MapEntry('Dönüş', '${yawChangeDeg.toStringAsFixed(0)}°')]
          : [MapEntry('Kat edilen', cm(travelCm.abs())), MapEntry('Yön', travelCm >= 0 ? 'İleri' : 'Geri')],
      TaskType.charging => [
          MapEntry('IR işaret', irSeenT == null ? 'aranıyor' : 'algılandı'),
          MapEntry('Şarj', charge),
        ],
      TaskType.integrated => [
          MapEntry('Yol', cm(pathCm)),
          MapEntry('En uzun bekleme', '${longestStatic(t).toStringAsFixed(1)} sn'),
          MapEntry('Kutu', boxDropT != null ? 'DÜŞTÜ' : (boxReported ? 'yerinde' : 'bilgi yok')),
          MapEntry('Şarj', charge),
        ],
    };
  }

  EvalResult finish(double t, {required double maxLinkGapS, required bool linkLostAtEnd}) {
    _closeStatic(t);
    final c = <Criterion>[];

    Criterion noFall() => Criterion(
          'Devrilme yok',
          fallT == null && telemetryCount > 0,
          telemetryCount == 0
              ? 'Eğim verisi alınamadı'
              : (fallT == null
                  ? 'En büyük eğim ${maxAbsTilt.toStringAsFixed(1)}° (sınır ${settings.fallAngleDeg.toStringAsFixed(0)}°)'
                  : '${fallT!.toStringAsFixed(1)}. saniyede devrildi'),
        );
    Criterion link() => Criterion(
          'Kablosuz iletişim (kesinti ≤ 2 sn)',
          telemetryCount > 0 && maxLinkGapS <= Spec.maxLinkGapS && !linkLostAtEnd,
          telemetryCount == 0
              ? 'Robottan veri alınamadı'
              : 'En uzun kesinti ${maxLinkGapS.toStringAsFixed(2)} sn · $telemetryCount mesaj',
        );

    switch (task) {
      case TaskType.staticBalance:
        final balanced = fallT ?? t;
        c.add(Criterion('30 sn dengede kalma', balanced >= Spec.staticBalanceS - 0.05,
            'Dengede kalınan süre ${balanced.toStringAsFixed(1)} sn'));
        c.add(noFall());
        c.add(link());
        if (hasDistance) {
          c.add(Criterion('Yerinde kalma', travelCm.abs() <= 10, 'Kayma ${travelCm.abs().toStringAsFixed(1)} cm',
              required: false));
        }

      case TaskType.direction:
        final exp = expected ?? ExpectedMove.forward;
        if (exp.isTurn) {
          final measured = yawChangeDeg.abs() < 20 ? null : (yawChangeDeg > 0 ? ExpectedMove.left : ExpectedMove.right);
          c.add(Criterion('Doğru yön (${exp.label})', hasYaw && measured == exp,
              !hasYaw ? 'Robot yaw (yön açısı) göndermiyor' : 'Ölçülen: ${measured?.label ?? 'dönüş yok'}'));
          c.add(Criterion(
            'Dönüş açısı (${Spec.minTurnDeg.toInt()}–${Spec.maxTurnDeg.toInt()}°)',
            hasYaw && yawChangeDeg.abs() >= Spec.minTurnDeg && yawChangeDeg.abs() <= Spec.maxTurnDeg,
            hasYaw ? '${yawChangeDeg.abs().toStringAsFixed(0)}°' : '—',
          ));
        } else {
          final measured = travelCm.abs() < 15 ? null : (travelCm > 0 ? ExpectedMove.forward : ExpectedMove.backward);
          final m = travelCm.abs() / 100;
          c.add(Criterion('Doğru yön (${exp.label})', hasDistance && measured == exp,
              !hasDistance ? 'Mesafe sensörü verisi yok' : 'Ölçülen: ${measured?.label ?? 'hareket yok'}'));
          c.add(Criterion(
            'Kat edilen mesafe (0,8–1,2 m)',
            hasDistance && m >= Spec.minDistanceM && m <= Spec.maxDistanceM,
            hasDistance ? '${m.toStringAsFixed(2)} m' : '—',
          ));
        }
        c.add(noFall());
        c.add(link());

      case TaskType.charging:
        _chargeCriteria(c);
        c.add(noFall());
        c.add(link());

      case TaskType.integrated:
        c.add(Criterion(
          'İlaç kutusu düşmedi',
          boxReported && boxDropT == null,
          !boxReported
              ? 'Robot kutu (yük sensörü) bilgisi göndermiyor'
              : (boxDropT == null ? 'Kutu görev boyunca yerinde' : '${boxDropT!.toStringAsFixed(1)}. saniyede düştü'),
        ));
        final wait = longestStatic(t, before: chargeStartT);
        c.add(Criterion('Kutuyla ≥ 5 sn dengede bekleme', wait >= Spec.integratedWaitS - 0.05,
            'En uzun bekleme ${wait.toStringAsFixed(1)} sn'));
        c.add(Criterion('Hedefe gitme (≥ 0,8 m yol)', hasDistance && pathCm / 100 >= Spec.integratedMinPathM,
            hasDistance ? 'Toplam yol ${(pathCm / 100).toStringAsFixed(2)} m' : 'Mesafe sensörü verisi yok'));
        _chargeCriteria(c);
        c.add(noFall());
        c.add(link());
    }

    final m = <MapEntry<String, String>>[
      MapEntry('Test süresi', '${t.toStringAsFixed(2)} sn'),
      if (hasDistance) MapEntry('Net yer değiştirme', '${(travelCm / 100).toStringAsFixed(3)} m'),
      if (hasDistance) MapEntry('Toplam yol', '${(pathCm / 100).toStringAsFixed(3)} m'),
      if (hasYaw) MapEntry('Toplam dönüş', '${yawChangeDeg.toStringAsFixed(1)}°'),
      MapEntry('En büyük eğim', '${maxAbsTilt.toStringAsFixed(1)}°'),
      if (firstMoveT != null) MapEntry('İlk hareket', '${firstMoveT!.toStringAsFixed(2)}. sn'),
      if (irSeenT != null) MapEntry('IR işaret algılandı', '${irSeenT!.toStringAsFixed(2)}. sn'),
      if (dockT != null) MapEntry('Yerleşme anı', '${dockT!.toStringAsFixed(2)}. sn'),
      if (chargeStartT != null) MapEntry('Şarj başlangıcı', '${chargeStartT!.toStringAsFixed(2)}. sn'),
      if (distAtCharge != null) MapEntry('Şarjda mesafe', '${distAtCharge!.toStringAsFixed(1)} cm'),
      if (tiltAtCharge != null) MapEntry('Şarjda eğim', '${tiltAtCharge!.toStringAsFixed(1)}°'),
      if (batteryStart != null) MapEntry('Pil (başlangıç)', '%${batteryStart!.toStringAsFixed(0)}'),
      if (batteryLast != null) MapEntry('Pil (bitiş)', '%${batteryLast!.toStringAsFixed(0)}'),
      MapEntry('Alınan mesaj', '$telemetryCount'),
      MapEntry('En uzun kesinti', '${maxLinkGapS.toStringAsFixed(2)} sn'),
    ];
    return EvalResult(c, m);
  }

  void _chargeCriteria(List<Criterion> c) {
    c.add(Criterion('Test şarjsız başladı', chargingAtStart == false,
        chargingAtStart == null ? 'Şarj bilgisi alınamadı' : (chargingAtStart! ? 'Başlangıçta zaten şarj oluyordu' : 'Başlangıçta şarj yok')));
    c.add(Criterion(
      'İstasyon IR ile algılandı',
      irSeenT != null,
      irReported ? (irSeenT == null ? '38 kHz işaret hiç alınmadı' : '${irSeenT!.toStringAsFixed(1)}. saniyede') : 'Robot IR bilgisi göndermiyor',
      required: irReported,
    ));
    c.add(Criterion('Şarj başladı (CHG)', chargeStartT != null,
        chargeStartT == null ? 'Şarj sinyali gelmedi' : '${chargeStartT!.toStringAsFixed(2)}. saniyede'));
    final delay = (chargeStartT != null && dockT != null) ? chargeStartT! - dockT! : null;
    c.add(Criterion('Yerleşmeden sonra ≤ 5 sn içinde şarj', delay != null && delay <= Spec.chargeDeadlineS,
        delay == null ? '—' : 'Gecikme ${delay.toStringAsFixed(2)} sn'));
    c.add(Criterion(
      'İstasyonda doğru yerleşme',
      atStationAtCharge == true,
      atStationAtCharge == null
          ? '—'
          : (distAtCharge != null
              ? 'Mesafe ${distAtCharge!.toStringAsFixed(1)} cm (≤ ${settings.dockDistanceCm.toStringAsFixed(0)} cm)'
              : (atStationAtCharge! ? 'Robot istasyonda' : 'Robot istasyonda değil')),
      required: stationSignalSeen,
    ));
  }
}

double _r(double x) => (x * 1000).roundToDouble() / 1000;
