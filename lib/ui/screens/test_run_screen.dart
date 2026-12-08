import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../analysis/motion.dart';
import '../../eval/evaluator.dart';
import '../../link/robot_link.dart';
import '../../models/settings.dart';
import '../../models/task.dart';
import '../../models/telemetry.dart';
import '../../storage/record_store.dart';
import '../widgets/common.dart';
import 'connect_screen.dart';
import 'result_screen.dart';

enum _Phase { ready, running, finishing }

/// One test: checks → "Testi Başlat" → live view → automatic evaluation → sealed record.
class TestRunScreen extends StatefulWidget {
  const TestRunScreen({super.key, required this.task});
  final TaskType task;

  @override
  State<TestRunScreen> createState() => _TestRunScreenState();
}

class _TestRunScreenState extends State<TestRunScreen> {
  late final RobotLink _link;
  late final AppSettings _settings;
  late final RecordStore _store;

  _Phase _phase = _Phase.ready;
  ExpectedMove _expected = ExpectedMove.forward;
  final _watch = Stopwatch();
  DateTime? _startedAt;
  TaskEvaluator? _eval;
  MotionAnalyzer? _analyzer;
  MotionSnapshot _motion = const MotionSnapshot();
  StreamSubscription<Telemetry>? _sub;
  Timer? _ticker;
  final List<Map<String, dynamic>> _telLog = [];
  final List<List<num?>> _track = [];

  @override
  void initState() {
    super.initState();
    _link = context.read<RobotLink>();
    _settings = context.read<SettingsStore>().value;
    _store = context.read<RecordStore>();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _sub?.cancel();
    WakelockPlus.disable();
    super.dispose();
  }

  double get _t => _watch.elapsedMicroseconds / 1e6;

  void _feed(double t, Telemetry tel) {
    final m = _analyzer!.update(t, tel);
    _eval!.add(t, tel, m);
    _motion = m;
    _telLog.add(tel.toLogJson(t));
    _track.add([_r(t), tel.distanceCm == null ? null : _r(tel.distanceCm!), tel.yawDeg, m.state.index, m.dir.index]);
  }

  void _start() {
    _startedAt = DateTime.now();
    _watch
      ..reset()
      ..start();
    _link.resetGapMonitor();
    _analyzer = MotionAnalyzer(_settings);
    _eval = TaskEvaluator(
      task: widget.task,
      settings: _settings,
      expected: widget.task == TaskType.direction ? _expected : null,
    );
    _telLog.clear();
    _track.clear();
    final seed = _link.latest;
    if (seed != null && _link.telemetryFresh) _feed(0, seed); // state at t = 0
    _sub = _link.telemetryStream.listen((tel) {
      if (_phase == _Phase.running) _feed(_t, tel);
    });
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_phase != _Phase.running) return;
      final reason = _eval!.autoFinishReason(_t);
      if (reason != null) {
        _finish(reason, auto: true);
      } else {
        setState(() {});
      }
    });
    WakelockPlus.enable();
    _link.send({'t': 'test', 'ev': 'start', 'task': widget.task.name});
    setState(() => _phase = _Phase.running);
  }

  Future<void> _finish(String reason, {bool auto = false, bool aborted = false}) async {
    if (_phase != _Phase.running) return;
    setState(() => _phase = _Phase.finishing);
    _ticker?.cancel();
    await _sub?.cancel();
    final t = _t;
    _watch.stop();
    final maxGap = math.max(_link.maxGapS, _link.currentGapS);
    final result = _eval!.finish(t, maxLinkGapS: maxGap, linkLostAtEnd: !_link.isConnected);
    final criteria = [
      if (aborted) const Criterion('Test tamamlandı', false, 'Kullanıcı testi iptal etti'),
      ...result.criteria,
    ];
    final passed = criteria.where((c) => c.required).every((c) => c.passed);
    _link.send({'t': 'test', 'ev': 'end', 'task': widget.task.name, 'pass': passed});

    final rec = await _store.append({
      'schema': 2,
      'app': 'robot_monitor 1.0.0',
      'task': widget.task.name,
      'params': {if (widget.task == TaskType.direction) 'expected': _expected.name},
      'startedAtMs': _startedAt!.millisecondsSinceEpoch,
      'startedAtIso': _startedAt!.toIso8601String(),
      'endedAtMs': DateTime.now().millisecondsSinceEpoch,
      'durationS': _r(t),
      'endReason': reason,
      'autoFinished': auto,
      'aborted': aborted,
      'verdict': passed ? 'GECTI' : 'KALDI',
      'criteria': [for (final c in criteria) c.toJson()],
      'metrics': [for (final m in result.metrics) [m.key, m.value]],
      'telemetry': _telLog,
      'events': _eval!.events,
      'track': _track,
      'trackColumns': ['t', 'distCm', 'yawDeg', 'state', 'dir'],
      'link': {
        'kind': _link.config?.kind.name,
        'endpoint': _link.config?.summary,
        'maxGapS': _r(maxGap),
        'dropouts': _link.dropouts,
      },
      'settings': _settings.toJson(),
    });
    if (!mounted) return;
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => ResultScreen(record: rec, justFinished: true)));
  }

  Future<void> _confirmAbort() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Test iptal edilsin mi?'),
        content: const Text('Test KALDI olarak kaydedilir. Kayıtlar silinemez ve değiştirilemez.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Devam et')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('İptal et')),
        ],
      ),
    );
    if (ok == true) _finish('Kullanıcı tarafından iptal edildi', aborted: true);
  }

  @override
  Widget build(BuildContext context) {
    context.watch<RobotLink>();
    return PopScope(
      canPop: _phase == _Phase.ready,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _phase == _Phase.running) _confirmAbort();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(widget.task.title)),
        body: _phase == _Phase.ready ? _readyView() : _runningView(),
        bottomNavigationBar: SafeArea(
          child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: _bottomButton()),
        ),
      ),
    );
  }

  // ---------- Ready ----------

  List<(bool ok, String text, bool blocking)> _checks() {
    final tel = _link.latest;
    final task = widget.task;
    return [
      (_link.isConnected, 'Robot bağlı', true),
      (_link.telemetryFresh, 'Pil, şarj ve eğim bilgisi geliyor', true),
      if (task == TaskType.direction && !_expected.isTurn) (tel?.distanceCm != null, 'Mesafe sensörü verisi geliyor', true),
      if (task == TaskType.direction && _expected.isTurn) (tel?.yawDeg != null, 'IMU yön açısı (yaw) geliyor', true),
      if (task == TaskType.charging || task == TaskType.integrated) ...[
        (tel != null && !tel.charging, 'Robot şu an şarj olmuyor', true),
        (tel?.ir != null, 'IR alıcı bilgisi geliyor', false),
        (tel?.distanceCm != null || tel?.docked != null, 'İstasyon mesafe / yerleşme bilgisi geliyor', false),
      ],
      if (task == TaskType.integrated) ...[
        (tel?.boxPresent == true, 'İlaç kutusu robot üzerinde', true),
        (tel?.distanceCm != null, 'Mesafe sensörü verisi geliyor', true),
      ],
    ];
  }

  Widget _readyView() {
    final t = Theme.of(context);
    final checks = _checks();
    return ListView(padding: const EdgeInsets.only(bottom: 16), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(widget.task.icon, color: t.colorScheme.primary),
              const SizedBox(width: 8),
              Text(widget.task.module, style: t.textTheme.labelLarge),
            ]),
            const SizedBox(height: 8),
            Text('Başarı ölçütü', style: t.textTheme.labelMedium),
            Text(widget.task.metric, style: t.textTheme.titleMedium),
            const SizedBox(height: 10),
            Text(widget.task.description, style: t.textTheme.bodyMedium),
          ]),
        ),
      ),
      if (widget.task == TaskType.direction)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Eldivenle verilecek komut', style: t.textTheme.titleSmall),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final m in ExpectedMove.values)
                  ChoiceChip(
                    avatar: Icon(m.icon, size: 18),
                    label: Text(m.label),
                    selected: _expected == m,
                    onSelected: (_) => setState(() => _expected = m),
                  ),
              ]),
            ]),
          ),
        ),
      Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(children: [
            for (final c in checks)
              ListTile(
                dense: true,
                leading: Icon(
                  c.$1 ? Icons.check_circle : (c.$3 ? Icons.cancel : Icons.error_outline),
                  color: c.$1 ? passColor : (c.$3 ? failColor : Colors.orange),
                ),
                title: Text(c.$2),
              ),
          ]),
        ),
      ),
      if (!_link.isConnected)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: OutlinedButton.icon(
            icon: const Icon(Icons.link),
            label: const Text('Robota bağlan'),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ConnectScreen())),
          ),
        ),
    ]);
  }

  // ---------- Running ----------

  Widget _runningView() {
    final t = Theme.of(context);
    final tel = _link.latest;
    final elapsed = _t;
    final gap = math.max(_link.maxGapS, _link.currentGapS);
    final progress = widget.task == TaskType.staticBalance ? (elapsed / Spec.staticBalanceS).clamp(0.0, 1.0) : null;

    return ListView(padding: const EdgeInsets.only(bottom: 16), children: [
      const SizedBox(height: 8),
      Center(
        child: Text(
          _fmt(elapsed),
          style: t.textTheme.displayLarge?.copyWith(
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      if (progress != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 4),
          child: LinearProgressIndicator(value: progress, minHeight: 6, borderRadius: BorderRadius.circular(3)),
        ),
      Center(
        child: Text(
          _phase == _Phase.finishing ? 'Değerlendiriliyor…' : 'Test sürüyor',
          style: t.textTheme.bodyMedium,
        ),
      ),
      const SizedBox(height: 12),
      MotionCard(motion: _motion),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(children: [
          Expanded(child: StatTile(label: 'Pil', value: batteryText(tel?.battery), icon: batteryIcon(tel?.battery, tel?.charging ?? false))),
          const SizedBox(width: 8),
          Expanded(
            child: StatTile(
              label: 'Şarj',
              value: tel == null ? '—' : (tel.charging ? 'Var' : 'Yok'),
              icon: Icons.bolt,
              color: tel?.charging == true ? passColor : null,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: StatTile(
              label: 'Eğim',
              value: tel?.tilt == null ? '—' : '${tel!.tilt!.toStringAsFixed(1)}°',
              icon: Icons.straighten,
              color: (tel?.tilt?.abs() ?? 0) >= _settings.recoverAngleDeg ? Colors.orange : null,
            ),
          ),
        ]),
      ),
      if (_eval != null)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              for (final e in _eval!.liveMetrics(elapsed))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(children: [
                    Expanded(child: Text(e.key, style: t.textTheme.bodyLarge)),
                    Text(e.value, style: t.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w700)),
                  ]),
                ),
            ]),
          ),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
        child: Row(children: [
          Icon(Icons.wifi_tethering, size: 16, color: gap > Spec.maxLinkGapS ? failColor : passColor),
          const SizedBox(width: 6),
          Text('${_link.rateHz.toStringAsFixed(1)} Hz · en uzun kesinti ${gap.toStringAsFixed(1)} sn',
              style: t.textTheme.bodySmall?.copyWith(color: gap > Spec.maxLinkGapS ? failColor : null)),
        ]),
      ),
    ]);
  }

  Widget _bottomButton() {
    switch (_phase) {
      case _Phase.ready:
        final canStart = _checks().where((c) => c.$3).every((c) => c.$1);
        return FilledButton.icon(
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 18), backgroundColor: passColor),
          icon: const Icon(Icons.play_arrow_rounded, size: 28),
          label: const Text('Testi Başlat', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          onPressed: canStart ? _start : null,
        );
      case _Phase.running:
        return FilledButton.icon(
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 18), backgroundColor: failColor),
          icon: const Icon(Icons.stop_rounded, size: 28),
          label: const Text('Testi Bitir', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          onPressed: () => _finish('Kullanıcı testi bitirdi'),
        );
      case _Phase.finishing:
        return const SizedBox(height: 56, child: Center(child: CircularProgressIndicator()));
    }
  }

  static String _fmt(double s) {
    final m = s ~/ 60;
    return '${m.toString().padLeft(2, '0')}:${(s - m * 60).toStringAsFixed(1).padLeft(4, '0')}';
  }
}

double _r(double x) => (x * 1000).roundToDouble() / 1000;
