import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:robot_monitor/analysis/motion.dart';
import 'package:robot_monitor/eval/evaluator.dart';
import 'package:robot_monitor/models/calibration.dart';
import 'package:robot_monitor/models/settings.dart';
import 'package:robot_monitor/models/task.dart';
import 'package:robot_monitor/models/telemetry.dart';
import 'package:robot_monitor/storage/record_store.dart';
import 'package:robot_monitor/vision/qr_geometry.dart';

/// Simulates the camera (15 fps poses, ±5 mm jitter) and the robot (1 Hz charge/tilt/battery)
/// and feeds both into an evaluator exactly like the test screen does.
class Sim {
  Sim(
    TaskType task, {
    ExpectedMove? expected,
    Offset? station,
    bool box = false,
    this.fps = 15,
  })  : boxOn = box,
        cameraTilt = task == TaskType.charging || task == TaskType.integrated,
        eval = TaskEvaluator(
          task: task,
          settings: const AppSettings(),
          expected: expected,
          stationFloor: station,
          boxMarkerConfigured: box,
          headingMarkersConfigured: true,
        ),
        analyzer = MotionAnalyzer(const AppSettings());

  final TaskEvaluator eval;
  final MotionAnalyzer analyzer;
  final double fps;
  double t = 0;
  Offset pos = const Offset(1.0, 0.5);
  double heading = math.pi / 2; // facing away from the camera
  bool boxOn;

  /// Tilt read by the camera from the robot code (camera-only tasks); otherwise from the robot.
  bool cameraTilt;
  bool visible = true;
  double tilt = 0.5;
  bool chg = false;
  double bat = 80;
  double _nextTel = 0;
  int _i = 0;
  String? autoReason;
  double? autoAt;

  /// Drives for [seconds] at [v] m/s along the heading while turning at [w] °/s.
  void run(double seconds, {double v = 0, double w = 0}) {
    final dt = 1 / fps;
    final end = t + seconds;
    while (t < end - 1e-9) {
      pos += Offset(math.cos(heading), math.sin(heading)) * (v * dt);
      heading = wrapAngle(heading + w * dt * math.pi / 180);
      _i++;
      final jitter = Offset(math.sin(_i * 1.7), math.cos(_i * 2.3)) * 0.005;
      final pose = RobotPose(
        t: t,
        position: visible ? pos + jitter : null,
        heading: visible ? heading : null,
        tiltDeg: visible && cameraTilt ? tilt : null,
        boxPos: visible && boxOn ? pos + const Offset(0.02, 0) : null,
      );
      if (t >= _nextTel - 1e-9) {
        eval.addTelemetry(t, Telemetry(receivedAt: DateTime.now(), battery: bat, charging: chg, tilt: tilt));
        _nextTel += 1.0;
      }
      eval.addPose(pose, analyzer.update(pose, tilt));
      autoReason ??= eval.autoFinishReason(t);
      if (autoReason != null) autoAt ??= t;
      t += dt;
    }
  }

  EvalResult finish({double gap = 1.0}) => eval.finish(t, maxLinkGapS: gap, linkLostAtEnd: false);
}

bool crit(EvalResult r, String prefix) => r.criteria.firstWhere((c) => c.label.startsWith(prefix)).passed;

void main() {
  group('Telemetry parsing', () {
    test('JSON line with sensor fields', () {
      final t = Telemetry.tryParse('{"t":"tel","bat":82,"chg":1,"tilt":-2.4,"dist":143.5,"ir":6,"yaw":12,"box":1,"seq":4}', DateTime.now())!;
      expect(t.battery, 82);
      expect(t.charging, isTrue);
      expect(t.tilt, -2.4);
      expect(t.distanceCm, 143.5);
      expect(t.irCentered, isTrue);
      expect(t.irText, 'Orta+Sağ');
      expect(t.boxPresent, isTrue);
      expect(t.seq, 4);
    });

    test('plain key=value and bare CSV', () {
      final a = Telemetry.tryParse('bat=55;chg=0;tilt=1.5;dist=30', DateTime.now())!;
      expect(a.battery, 55);
      expect(a.distanceCm, 30);
      final b = Telemetry.tryParse('70,1,-3', DateTime.now())!;
      expect(b.charging, isTrue);
      expect(b.tilt, -3);
    });

    test('ignores non-telemetry messages', () {
      expect(Telemetry.tryParse('{"t":"ack"}', DateTime.now()), isNull);
      expect(Telemetry.tryParse('hello', DateTime.now()), isNull);
    });
  });


  group('QR side view', () {
    // Square code in image pixels (y down), rotated clockwise by [deg] (top leans right).
    QrSighting square(QrRole role, Offset c, double side, {double deg = 0}) {
      final a = deg * math.pi / 180;
      Offset rot(Offset v) => Offset(v.dx * math.cos(a) - v.dy * math.sin(a), v.dx * math.sin(a) + v.dy * math.cos(a));
      final h = side / 2;
      return QrSighting(role, [
        c + rot(Offset(-h, -h)),
        c + rot(Offset(h, -h)),
        c + rot(Offset(h, h)),
        c + rot(Offset(-h, h)),
      ], const Size(1920, 1080));
    }

    test('only our own payloads are accepted', () {
      expect(roleOfPayload(QrCodes.robot), QrRole.robot);
      expect(roleOfPayload(QrCodes.station), QrRole.station);
      expect(roleOfPayload('YTU-CDTP-5A-ROBOT'), isNull);
      expect(roleOfPayload('https://example.com'), isNull);
      expect(roleOfPayload(null), isNull);
    });

    test('size and rotation of a code', () {
      final s = square(QrRole.robot, const Offset(500, 500), 100, deg: 10);
      expect(s.sidePx, closeTo(100, 1e-6));
      expect(s.uprightAngleDeg, closeTo(10, 1e-6));
      expect(s.center.dx, closeTo(500, 1e-6));
    });

    test('distance uses the code size as the ruler', () {
      const v = SideView(qrSizeM: 0.045, forwardIsRight: true);
      final robot = square(QrRole.robot, const Offset(1100, 600), 90); // 0.5 mm per px
      expect(v.positionM(robot, const Offset(700, 600)), closeTo(0.2, 1e-9));
    });

    test('tilt is measured against the level station code, signed by the robot front', () {
      final station = square(QrRole.station, const Offset(300, 700), 90, deg: 2); // phone rolled 2°
      final robot = square(QrRole.robot, const Offset(900, 600), 90, deg: 12);
      expect(const SideView(qrSizeM: 0.045, forwardIsRight: true).tiltDeg(robot, station: station), closeTo(10, 1e-6));
      expect(const SideView(qrSizeM: 0.045, forwardIsRight: false).tiltDeg(robot, station: station), closeTo(-10, 1e-6));
      expect(
          const SideView(qrSizeM: 0.045, forwardIsRight: true, tiltOffsetDeg: 1.5).tiltDeg(robot, station: station),
          closeTo(8.5, 1e-6));
    });

    test('pose from one frame', () {
      const cal = Calibration(qrSizeM: 0.045, forwardIsRight: false, stationCenter: Offset(0.25, 0.6));
      final found = {
        QrRole.robot: square(QrRole.robot, const Offset(1200, 600), 90),
        QrRole.station: square(QrRole.station, const Offset(480, 648), 90),
      };
      final pose = RobotPose.fromQr(1.0, found, cal, ScaleFilter());
      expect(pose.visible, isTrue);
      expect(pose.stationVisible, isTrue);
      expect(pose.position!.dx, closeTo((1200 - 480) * 0.0005, 1e-9));
      expect(pose.heading, closeTo(math.pi, 1e-9));
      expect(pose.tiltDeg, closeTo(0, 1e-9));
      expect(RobotPose.fromQr(1.0, const {}, cal, ScaleFilter()).visible, isFalse);
    });

    test('a 180° turned phone keeps the code orientation', () {
      final s = square(QrRole.robot, const Offset(500, 400), 100, deg: 5).rotated180();
      expect(s.center, const Offset(1420, 680));
      expect(s.uprightAngleDeg, closeTo(5 - 180, 1e-6));
    });
  });

  group('Motion analysis (camera)', () {
    MotionSnapshot drive(double v, double w, {double heading = math.pi / 2, double tilt = 0.5}) {
      final a = MotionAnalyzer(const AppSettings());
      var pos = const Offset(1, 1);
      var hd = heading;
      MotionSnapshot? m;
      for (var i = 0; i < 20; i++) {
        final t = i / 15;
        m = a.update(RobotPose(t: t, position: pos, heading: hd), tilt);
        pos += Offset(math.cos(hd), math.sin(hd)) * (v / 15);
        hd += w / 15 * math.pi / 180;
      }
      return m!;
    }

    test('forward, backward, turning and static are recognised', () {
      final f = drive(0.2, 0);
      expect(f.state, MotionState.moving);
      expect(f.dir, MoveDir.forward);
      expect(drive(-0.2, 0).dir, MoveDir.backward);
      final l = drive(0, 45);
      expect(l.state, MotionState.turning);
      expect(l.dir, MoveDir.left);
      expect(drive(0, -45).dir, MoveDir.right);
      expect(drive(0, 0).state, MotionState.staticBalance);
    });

    test('tilt from the robot gives recovering / fallen', () {
      expect(drive(0, 0, tilt: 12).state, MotionState.recovering);
      expect(drive(0, 0, tilt: 50).state, MotionState.fallen);
    });
  });

  group('Statik denge', () {
    test('30 s balanced in place passes and ends by itself', () {
      final s = Sim(TaskType.staticBalance)..run(31);
      expect(s.autoReason, '30 sn tamamlandı');
      final r = s.finish();
      expect(r.passed, isTrue, reason: r.criteria.map((c) => '${c.label}: ${c.detail}').join('\n'));
    });

    test('a fall fails and ends the test', () {
      final s = Sim(TaskType.staticBalance)..run(10);
      s.tilt = 60;
      s.run(2);
      expect(s.autoReason, 'Robot devrildi');
      final r = s.finish();
      expect(r.passed, isFalse);
      expect(crit(r, 'Devrilme yok'), isFalse);
    });

    test('drifting away from the start position fails', () {
      final s = Sim(TaskType.staticBalance)
        ..run(5)
        ..run(5, v: 0.1)
        ..run(21);
      expect(crit(s.finish(), 'Yerinde kalma'), isFalse);
    });

    test('robot not visible to the camera fails', () {
      final s = Sim(TaskType.staticBalance)..visible = false;
      s.run(31);
      expect(crit(s.finish(), 'Robot QR kodu'), isFalse);
    });
  });

  group('Robot yönlendirmesi', () {
    test('forward 1.0 m passes; the test ends 2 s after the robot stops', () {
      final s = Sim(TaskType.direction, expected: ExpectedMove.forward)
        ..run(1)
        ..run(5, v: 0.2)
        ..run(4);
      expect(s.autoReason, 'Robot durdu');
      expect(s.autoAt, lessThan(9.0));
      final r = s.finish();
      expect(r.passed, isTrue, reason: r.criteria.map((c) => '${c.label}: ${c.detail}').join('\n'));
      expect(s.eval.netDistanceM, closeTo(1.0, 0.05));
    });

    test('wrong direction fails', () {
      final s = Sim(TaskType.direction, expected: ExpectedMove.forward)
        ..run(1)
        ..run(5, v: -0.2)
        ..run(3);
      final r = s.finish();
      expect(crit(r, 'Doğru yön'), isFalse);
      expect(crit(r, 'Kat edilen mesafe'), isTrue);
    });

    test('too short a distance fails', () {
      final s = Sim(TaskType.direction, expected: ExpectedMove.backward)
        ..run(1)
        ..run(2.5, v: -0.2)
        ..run(3);
      final r = s.finish();
      expect(crit(r, 'Doğru yön'), isTrue);
      expect(crit(r, 'Kat edilen mesafe'), isFalse);
    });

    test('a 90° left turn passes as left and fails as right', () {
      Sim turn(ExpectedMove e) => Sim(TaskType.direction, expected: e)
        ..run(1)
        ..run(3, w: 30)
        ..run(3);
      expect(turn(ExpectedMove.left).finish().passed, isTrue);
      expect(crit(turn(ExpectedMove.right).finish(), 'Doğru yön'), isFalse);
    });
  });

  group('Şarj etme (yalnız kamera)', () {
    const station = Offset(1.0, 1.5);

    Sim dock({Offset target = station, double stay = 3}) {
      final s = Sim(TaskType.charging, station: station)..run(1);
      final d = target - s.pos;
      s.heading = math.atan2(d.dy, d.dx);
      s.run(d.distance / 0.25, v: 0.25);
      s.run(stay);
      return s;
    }

    test('robot reaches the charging position and stays: latched, pass', () {
      final s = dock();
      expect(s.autoReason, 'Robot istasyona kenetlendi');
      final r = s.finish();
      expect(r.passed, isTrue, reason: r.criteria.map((c) => '${c.label}: ${c.detail}').join('\n'));
      expect(r.criteria.any((c) => c.label.startsWith('Kablosuz')), isFalse);
    });

    test('stopping 40 cm short of the station is not latched', () {
      final s = dock(target: const Offset(1.0, 1.1));
      expect(s.autoReason, isNull);
      expect(crit(s.finish(), 'İstasyona kenetlendi'), isFalse);
    });

    test('passing through the station without stopping is not latched', () {
      final s = Sim(TaskType.charging, station: station)
        ..run(1)
        ..run(8, v: 0.25)
        ..run(1);
      expect(crit(s.finish(), 'İstasyona kenetlendi'), isFalse);
    });

    test('robot data is ignored (no telemetry needed)', () {
      final s = dock();
      expect(s.eval.telemetryCount, 0);
      s.chg = true;
      expect(s.finish().passed, isTrue);
    });

    test('a fall seen by the camera fails', () {
      final s = Sim(TaskType.charging, station: station)..run(1);
      s.tilt = 70;
      s.run(1);
      expect(s.autoReason, 'Robot devrildi');
      expect(crit(s.finish(), 'Devrilme yok'), isFalse);
    });

    test('standing on the station from the start does not count as latching', () {
      final s = Sim(TaskType.charging, station: const Offset(1.0, 0.5))..run(6);
      expect(s.autoReason, isNull);
      expect(crit(s.finish(), 'İstasyona kenetlendi'), isFalse);
    });

    test('no charging position saved fails', () {
      final s = Sim(TaskType.charging)..run(3);
      expect(crit(s.finish(), 'İstasyona kenetlendi'), isFalse);
    });
  });

  group('Bütünleşik görev (yalnız kamera)', () {
    const station = Offset(1.0, 0.5);

    Sim mission({double wait = 6}) {
      final s = Sim(TaskType.integrated, station: station)
        ..run(1)
        ..run(4, v: 0.25) // 1 m out
        ..run(wait); // balances in place
      s.heading = -math.pi / 2;
      s.run(4, v: 0.25); // back to the station
      s.run(3);
      return s;
    }

    test('move, balance ≥ 5 s, latch: pass', () {
      final s = mission();
      expect(s.autoReason, 'Robot istasyona kenetlendi');
      final r = s.finish();
      expect(r.passed, isTrue, reason: r.criteria.map((c) => '${c.label}: ${c.detail}').join('\n'));
    });

    test('too short a balance wait fails', () {
      expect(crit(mission(wait: 2).finish(), 'Dengede bekleme'), isFalse);
    });

    test('standing still before moving does not count as the balance wait', () {
      final s = Sim(TaskType.integrated, station: station)
        ..run(8) // idle at the start
        ..run(4, v: 0.25);
      s.heading = -math.pi / 2;
      s.run(4, v: 0.25);
      s.run(3);
      expect(crit(s.finish(), 'Dengede bekleme'), isFalse);
    });
  });

  test('event log labels never crash on new event types', () {
    expect(eventLabel({'t': 1, 'event': 'latched'}), 'İSTASYONA KENETLENDİ');
    expect(eventLabel({'t': 1, 'event': 'dock_request'}), contains('OTONOM'));
    expect(eventLabel({'t': 1, 'state': 'moving', 'dir': 'forward'}), 'Hareket ediyor');
    expect(eventDirLabel({'t': 1, 'state': 'moving', 'dir': 'forward'}), 'İleri');
    expect(eventLabel({'t': 1, 'event': 'something_new'}), 'something_new');
    expect(eventDirLabel({'t': 1, 'event': 'latched'}), '');
  });

  group('Wireless link', () {
    test('a gap longer than 2 s fails', () {
      final s = Sim(TaskType.staticBalance)..run(31);
      expect(crit(s.finish(gap: 3.2), 'Kablosuz iletişim'), isFalse);
    });
  });

  group('Tamper-evident records', () {
    late Directory tmp;
    late RecordStore store;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('rec');
      store = RecordStore();
      await store.init(baseDir: tmp);
    });
    tearDown(() => tmp.delete(recursive: true));

    Map<String, dynamic> body(String verdict) => {
          'task': 'staticBalance',
          'startedAtMs': 1,
          'durationS': 30.1,
          'verdict': verdict,
          'criteria': [],
          'metrics': [],
        };

    test('chain verifies, and an edited verdict is detected', () async {
      final a = await store.append(body('KALDI'));
      await store.append(body('GECTI'));
      await store.reload();
      expect(store.records.every((r) => store.statusOf(r.id).isOk), isTrue);

      final f = store.jsonFile(a);
      await f.writeAsString((await f.readAsString()).replaceFirst('KALDI', 'GECTI'));
      await store.reload();
      expect(store.statusOf(a.id), IntegrityStatus.recordModified);
    });

    test('deleting a record breaks the chain', () async {
      final a = await store.append(body('KALDI'));
      await store.append(body('GECTI'));
      await store.jsonFile(a).delete();
      await store.reload();
      expect(store.statusOf(store.records.single.id), IntegrityStatus.chainBroken);
    });

    test('video is sealed with the record; editing it is detected', () async {
      final v = File('${tmp.path}/tmp.mp4')..writeAsBytesSync(List.filled(1000, 7));
      final a = await store.append(body('GECTI'), videoTemp: v);
      expect(a.videoFile, '${a.id}.mp4');
      expect(await store.verify(a), IntegrityStatus.ok);
      store.videoOf(a)!.writeAsBytesSync(List.filled(1000, 8));
      expect(await store.verify(a), IntegrityStatus.videoModified);
      store.videoOf(a)!.deleteSync();
      expect(await store.verify(a), IntegrityStatus.videoMissing);
    });
  });
}
