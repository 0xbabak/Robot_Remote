import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:robot_monitor/analysis/motion.dart';
import 'package:robot_monitor/eval/evaluator.dart';
import 'package:robot_monitor/models/settings.dart';
import 'package:robot_monitor/models/task.dart';
import 'package:robot_monitor/models/telemetry.dart';
import 'package:robot_monitor/storage/record_store.dart';

/// Feeds synthetic telemetry at [hz] into an evaluator, like the test screen does.
class Run {
  Run(TaskType task, {ExpectedMove? expected, this.hz = 5})
      : eval = TaskEvaluator(task: task, settings: const AppSettings(), expected: expected),
        analyzer = MotionAnalyzer(const AppSettings());

  final TaskEvaluator eval;
  final MotionAnalyzer analyzer;
  final double hz;
  double t = 0;

  void hold(double seconds, Telemetry Function(double t) f) {
    final end = t + seconds;
    while (t < end - 1e-9) {
      final tel = f(t);
      eval.add(t, tel, analyzer.update(t, tel));
      t += 1 / hz;
    }
  }

  EvalResult finish({double gap = 0.3}) => eval.finish(t, maxLinkGapS: gap, linkLostAtEnd: false);
}

Telemetry tel({
  double tilt = 0.5,
  bool chg = false,
  double? dist,
  double? yaw,
  int? ir,
  bool? box,
  double bat = 80,
}) =>
    Telemetry(
      receivedAt: DateTime.now(),
      battery: bat,
      charging: chg,
      tilt: tilt,
      distanceCm: dist,
      yawDeg: yaw,
      ir: ir,
      boxPresent: box,
    );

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

  group('Motion analysis', () {
    test('distance falling = moving forward; rising = backward', () {
      final a = MotionAnalyzer(const AppSettings());
      MotionSnapshot? m;
      for (var i = 0; i < 10; i++) {
        m = a.update(i * 0.2, tel(dist: 200 - i * 4.0)); // 20 cm/s toward the wall
      }
      expect(m!.state, MotionState.moving);
      expect(m.dir, MoveDir.forward);
      for (var i = 0; i < 10; i++) {
        m = a.update(2 + i * 0.2, tel(dist: 164 + i * 4.0));
      }
      expect(m!.dir, MoveDir.backward);
    });

    test('yaw increasing = turning left, tilt marks recovery and fall', () {
      final a = MotionAnalyzer(const AppSettings());
      MotionSnapshot? m;
      for (var i = 0; i < 10; i++) {
        m = a.update(i * 0.2, tel(dist: 100, yaw: i * 9.0));
      }
      expect(m!.state, MotionState.turning);
      expect(m.dir, MoveDir.left);
      expect(a.update(2.2, tel(dist: 100, yaw: 81, tilt: 12)).state, MotionState.recovering);
      expect(a.update(2.4, tel(dist: 100, yaw: 81, tilt: 60)).state, MotionState.fallen);
    });
  });

  group('Statik denge', () {
    test('passes after 30 s upright', () {
      final r = Run(TaskType.staticBalance);
      r.hold(30.2, (_) => tel(dist: 100));
      expect(r.eval.autoFinishReason(r.t), isNotNull);
      expect(r.finish().passed, isTrue);
    });

    test('fails on fall', () {
      final r = Run(TaskType.staticBalance);
      r.hold(10, (_) => tel(dist: 100));
      r.hold(1, (_) => tel(dist: 100, tilt: 70));
      expect(r.eval.autoFinishReason(r.t), 'Robot devrildi');
      expect(r.finish().passed, isFalse);
    });

    test('fails when the link dropped for more than 2 s', () {
      final r = Run(TaskType.staticBalance);
      r.hold(30.2, (_) => tel(dist: 100));
      expect(r.finish(gap: 2.6).passed, isFalse);
    });
  });

  group('Robot yönlendirmesi', () {
    Run drive(double cm, ExpectedMove exp) {
      final r = Run(TaskType.direction, expected: exp);
      r.hold(1, (_) => tel(dist: 200));
      final start = r.t, dur = cm.abs() / 20;
      r.hold(dur, (t) => tel(dist: 200 - cm * (t - start) / dur));
      r.hold(3, (_) => tel(dist: 200 - cm));
      return r;
    }

    test('1 m forward passes', () {
      final r = drive(100, ExpectedMove.forward);
      expect(r.eval.autoFinishReason(r.t), 'Robot durdu');
      final res = r.finish();
      expect(res.passed, isTrue, reason: res.criteria.map((c) => '${c.label}: ${c.detail}').join('\n'));
    });

    test('wrong direction fails', () {
      expect(drive(-100, ExpectedMove.forward).finish().passed, isFalse);
    });

    test('too short (0.5 m) fails only the distance criterion', () {
      final res = drive(50, ExpectedMove.forward).finish();
      expect(crit(res, 'Doğru yön'), isTrue);
      expect(crit(res, 'Kat edilen mesafe'), isFalse);
    });

    test('left 90° turn passes', () {
      final r = Run(TaskType.direction, expected: ExpectedMove.left);
      r.hold(1, (_) => tel(dist: 100, yaw: 0));
      final s = r.t;
      r.hold(2, (t) => tel(dist: 100, yaw: 45 * (t - s)));
      r.hold(3, (_) => tel(dist: 160, yaw: 90));
      expect(r.finish().passed, isTrue);
    });
  });

  group('Şarj etme', () {
    Run dockAndCharge(double chargeDelay, {int ir = 2}) {
      final r = Run(TaskType.charging);
      r.hold(1, (_) => tel(dist: 60, ir: ir));
      final s = r.t;
      r.hold(2.7, (t) => tel(dist: 60 - 20 * (t - s), ir: ir)); // drive in to ~6 cm
      r.hold(chargeDelay, (_) => tel(dist: 6, ir: ir));
      r.hold(2.5, (_) => tel(dist: 6, ir: ir, chg: true));
      return r;
    }

    test('charge 2 s after docking passes', () {
      final r = dockAndCharge(2);
      expect(r.eval.autoFinishReason(r.t), 'Şarj başladı');
      final res = r.finish();
      expect(res.passed, isTrue, reason: res.criteria.map((c) => '${c.label}: ${c.detail}').join('\n'));
    });

    test('charge 7 s after docking fails', () {
      expect(crit(dockAndCharge(7).finish(), 'Yerleşmeden sonra'), isFalse);
    });

    test('IR beacon never seen fails', () {
      expect(crit(dockAndCharge(2, ir: 0).finish(), 'İstasyon IR'), isFalse);
    });

    test('already charging at start fails', () {
      final r = Run(TaskType.charging);
      r.hold(5, (_) => tel(dist: 6, ir: 2, chg: true));
      expect(r.finish().passed, isFalse);
    });
  });

  group('Bütünleşik görev', () {
    Run mission({bool dropBox = false}) {
      final r = Run(TaskType.integrated);
      r.hold(2, (_) => tel(dist: 150, ir: 0, box: true));
      var s = r.t;
      r.hold(5, (t) => tel(dist: 150 - 20 * (t - s), ir: 2, box: !dropBox || t - s < 2)); // 1 m to target
      r.hold(6, (_) => tel(dist: 50, ir: 2, box: !dropBox)); // wait 6 s
      s = r.t;
      r.hold(2.2, (t) => tel(dist: 50 - 20 * (t - s), ir: 2, box: !dropBox)); // to station
      r.hold(1.5, (_) => tel(dist: 6, ir: 2, box: !dropBox));
      r.hold(2.5, (_) => tel(dist: 6, ir: 2, box: !dropBox, chg: true));
      return r;
    }

    test('full mission passes', () {
      final res = mission().finish();
      expect(res.passed, isTrue, reason: res.criteria.map((c) => '${c.label}: ${c.detail}').join('\n'));
    });

    test('dropped box fails and ends the test', () {
      final r = mission(dropBox: true);
      expect(r.eval.boxDropT, isNotNull);
      expect(crit(r.finish(), 'İlaç kutusu'), isFalse);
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
  });
}
