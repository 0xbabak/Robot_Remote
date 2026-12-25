import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:robot_monitor/analysis/motion.dart';
import 'package:robot_monitor/eval/evaluator.dart';
import 'package:robot_monitor/models/settings.dart';
import 'package:robot_monitor/models/task.dart';
import 'package:robot_monitor/models/telemetry.dart';
import 'package:robot_monitor/storage/record_store.dart';
import 'package:robot_monitor/vision/aruco_tracker.dart';
import 'package:robot_monitor/vision/marker_geometry.dart';

/// Simulates the camera (15 fps poses, ±5 mm jitter) and the robot (1 Hz charge/tilt/battery)
/// and feeds both into an evaluator exactly like the test screen does.
class Sim {
  Sim(
    TaskType task, {
    ExpectedMove? expected,
    Offset? station,
    this.fps = 15,
  })  : cameraTilt = task == TaskType.charging || task == TaskType.integrated,
        eval = TaskEvaluator(
          task: task,
          settings: const AppSettings(),
          expected: expected,
          stationFloor: station,
          headingMarkersConfigured: true,
        ),
        analyzer = MotionAnalyzer(const AppSettings());

  final TaskEvaluator eval;
  final MotionAnalyzer analyzer;
  final double fps;
  double t = 0;
  Offset pos = const Offset(1.0, 0.5);
  double heading = math.pi / 2; // facing away from the camera

  /// Tilt read by the camera from the robot marker (camera-only tasks); otherwise from the robot.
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
      final t = Telemetry.tryParse('{"t":"tel","bat":82,"chg":1,"tilt":-2.4,"dist":143.5,"ir":6,"yaw":12,"seq":4}', DateTime.now())!;
      expect(t.battery, 82);
      expect(t.charging, isTrue);
      expect(t.tilt, -2.4);
      expect(t.distanceCm, 143.5);
      expect(t.irCentered, isTrue);
      expect(t.irText, 'Orta+Sağ');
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


  group('ArUco markers on top, camera looking down', () {
    const frame = Size(1920, 1080);
    const k = Intrinsics(0.77 * 1920, 960, 540);
    const deg = math.pi / 180;

    // World: X right, Y away from the camera, Z up. Phone 1.2 m above the floor, a little to
    // the side, tilted 50° down.
    const camAt = V3(0, 0, 1.2);
    const pitch = 50 * deg;
    const cx = V3(1, 0, 0);
    final cz = V3(0, math.cos(pitch), -math.sin(pitch));
    final cy = cz.cross(cx); // image down
    V3 toCam(V3 w) {
      final d = w - camAt;
      return V3(d.dot(cx), d.dot(cy), d.dot(cz));
    }

    V3 dirToCam(V3 w) => V3(w.dot(cx), w.dot(cy), w.dot(cz));

    const up = V3(0, 0, 1);
    // Station marker flat on the station top (15 cm high), turned 15° on the station.
    const stationYaw = 15 * deg;
    final sRight = V3(math.cos(stationYaw), math.sin(stationYaw), 0);
    final sFwd = up.cross(sRight);
    const stationAt = V3(-0.2, 0.9, 0.15);

    MarkerSighting square(MarkerRole role, V3 centre, V3 x, V3 y, double size, {math.Random? noise}) {
      final h = size / 2;
      final pts = [centre - x * h + y * h, centre + x * h + y * h, centre + x * h - y * h, centre - x * h - y * h];
      return MarkerSighting(role, [
        for (final p in pts)
          k.project(toCam(p)) +
              (noise == null ? Offset.zero : Offset(noise.nextDouble() - 0.5, noise.nextDouble() - 0.5)),
      ], frame);
    }

    MarkerSighting station({math.Random? noise}) =>
        square(MarkerRole.station, stationAt, sRight, sFwd, MarkerIds.stationSizeM, noise: noise);

    /// Top marker of a robot at floor point [at] (metres, station frame), heading [hDeg]
    /// (station frame, CCW from above) and leaning forward by [tiltDeg]; its top is 12 cm
    /// higher than the station top.
    MarkerSighting robot(Offset at, double hDeg, double tiltDeg, {math.Random? noise, double size = 0.05}) {
      final h = hDeg * deg, a = tiltDeg * deg;
      final f = sRight * math.cos(h) + sFwd * math.sin(h);
      final y = f * math.cos(a) - up * math.sin(a);
      final x = f.cross(up);
      final centre = stationAt + sRight * at.dx + sFwd * at.dy + up * 0.12;
      return square(MarkerRole.robot, centre, x, y, size, noise: noise);
    }

    test('only our own three IDs are used', () {
      expect(roleOfId(917), MarkerRole.robot);
      expect(roleOfId(918), MarkerRole.station);
      expect(roleOfId(919), MarkerRole.box);
      expect(roleOfId(0), isNull);
      expect(roleOfId(23), isNull);
      final all = MarkerIds.bits.values.map((b) => b.toString()).toSet();
      expect(all.length, 3);
      for (final b in MarkerIds.bits.values) {
        expect(b.length, 5);
        expect(b.every((r) => r.length == 5), isTrue);
      }
    });

    test('raw sensor points are turned upright', () {
      // 1920×1080 sensor, image turned 90° clockwise → 1080×1920 upright.
      expect(uprightPoint(0, 0, 90, 1920, 1080), const Offset(1080, 0));
      expect(uprightPoint(1920, 1080, 90, 1920, 1080), const Offset(0, 1920));
      expect(uprightPoint(100, 50, 180, 1920, 1080), const Offset(1820, 1030));
      expect(uprightPoint(100, 50, 270, 1920, 1080), const Offset(50, 1820));
      expect(uprightPoint(100, 50, 0, 1920, 1080), const Offset(100, 50));
    });

    test('pose of the flat station marker is recovered exactly', () {
      final p = poseFromSquare(station().corners, MarkerIds.stationSizeM, k)!;
      expect((p.t - toCam(stationAt)).length, lessThan(1e-6));
      expect((p.zAxis - dirToCam(up)).length, lessThan(1e-6)); // its face points up
      expect((p.yAxis - dirToCam(sFwd)).length, lessThan(1e-6));
    });

    for (final c in [
      (at: const Offset(0.5, 0.1), h: 0.0, tilt: 0.0),
      (at: const Offset(0.2, -0.3), h: 90.0, tilt: 6.0),
      (at: const Offset(-0.1, 0.4), h: 180.0, tilt: -10.0),
      (at: const Offset(0.8, -0.2), h: -135.0, tilt: 3.0),
    ]) {
      test('floor position, heading and tilt: ${c.at}, ${c.h}°, tilt ${c.tilt}°', () {
        final floor = FloorFrame.ofStation(poseFromSquare(station().corners, MarkerIds.stationSizeM, k)!);
        final rp = poseFromSquare(robot(c.at, c.h, c.tilt).corners, 0.05, k)!;
        final m = floor.robot(rp);
        expect(m.position.dx, closeTo(c.at.dx, 1e-6));
        expect(m.position.dy, closeTo(c.at.dy, 1e-6));
        expect(wrapAngle(m.heading - c.h * deg).abs(), lessThan(1e-5));
        expect(m.tiltDeg, closeTo(c.tilt, 1e-4));
        // The constrained fit used on live frames agrees with the exact pose.
        final u = floor.measure(robot(c.at, c.h, c.tilt).corners, 0.05, k, priorLeanDeg: c.tilt)!;
        expect((u.position - c.at).distance, lessThan(1e-3));
        expect(radToDeg(wrapAngle(u.heading - c.h * deg)).abs(), lessThan(0.05));
        expect(u.tiltDeg, closeTo(c.tilt, 0.05));
      });
    }

    test('with ±0.5 px corner noise the pose stays usable', () {
      final rnd = math.Random(7);
      final floor = FloorFrame.ofStation(poseFromSquare(station().corners, MarkerIds.stationSizeM, k)!);
      for (final c in [
        (at: const Offset(0.3, 0.1), h: 20.0),
        (at: const Offset(-0.1, 0.4), h: -45.0),
        (at: const Offset(0.9, 0.5), h: 120.0),
        (at: const Offset(0.2, -0.3), h: 180.0),
      ]) {
        var maxPos = 0.0, maxHead = 0.0, maxTilt = 0.0;
        var prior = 0.0; // as in the estimator: the previous frame's lean
        for (var i = 0; i < 100; i++) {
          final m = floor.measure(robot(c.at, c.h, 2, noise: rnd).corners, 0.05, k, priorLeanDeg: prior)!;
          prior = m.tiltDeg;
          maxPos = math.max(maxPos, (m.position - c.at).distance);
          maxHead = math.max(maxHead, radToDeg(wrapAngle(m.heading - c.h * deg)).abs());
          maxTilt = math.max(maxTilt, (m.tiltDeg - 2).abs());
        }
        // Single-frame worst case; the estimator smooths across frames on top of this.
        expect(maxPos, lessThan(0.025), reason: 'position at ${c.at}');
        expect(maxHead, lessThan(5), reason: 'heading at ${c.h}°');
        expect(maxTilt, lessThan(4), reason: 'tilt at ${c.h}°');
      }
    });

    test('estimator: floor from the station, a full 90° turn is seen, box marker shown', () {
      final est = MarkerPoseEstimator();
      final box = square(MarkerRole.box, stationAt + sRight * 0.3 + sFwd * 0.2 + up * 0.17, sRight, sFwd,
          MarkerIds.boxSizeM);
      RobotPose? first, last;
      for (var i = 0; i <= 30; i++) {
        final pose = est.update(i / 15, {
          MarkerRole.station: station(),
          MarkerRole.robot: robot(const Offset(0.3, 0.2), 3.0 * i, 0),
          MarkerRole.box: box,
        });
        first ??= pose;
        last = pose;
      }
      expect(est.floorFromStation, isTrue);
      expect(first!.visible && first.boxVisible && first.stationVisible, isTrue);
      expect((last!.position! - const Offset(0.3, 0.2)).distance, lessThan(1e-3));
      expect(radToDeg(first.heading!), closeTo(0, 0.1));
      // the smoothed heading trails a 45°/s turn by ≈ 4.5°
      expect(radToDeg(last.heading!), closeTo(90, 6));
      expect(last.tiltDeg, closeTo(0, 0.1));
      expect(est.update(3.0, const {}).visible, isFalse);
    });

    test('estimator without the station: positions from where the robot started', () {
      final est = MarkerPoseEstimator();
      final a = est.update(0, {MarkerRole.robot: robot(const Offset(0.1, 0.1), 30, 0)});
      expect(a.position!.distance, lessThan(1e-3));
      Offset? p;
      for (var i = 1; i <= 10; i++) {
        p = est.update(i / 15, {MarkerRole.robot: robot(const Offset(0.6, 0.1), 30, 0)}).position;
      }
      expect(est.floorFromStation, isFalse);
      expect(p!.distance, closeTo(0.5, 2e-3));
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
      expect(crit(s.finish(), 'Robot işaretçisi'), isFalse);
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

    test('station marker never seen fails', () {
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
