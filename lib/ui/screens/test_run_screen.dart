import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../analysis/motion.dart';
import '../../eval/evaluator.dart';
import '../../link/robot_link.dart';
import '../../models/calibration.dart';
import '../../models/settings.dart';
import '../../models/task.dart';
import '../../models/telemetry.dart';
import '../../storage/record_store.dart';
import '../../vision/camera_session.dart';
import '../../vision/qr_geometry.dart';
import '../../vision/qr_tracker.dart';
import '../widgets/common.dart';
import '../widgets/tracking_overlay.dart';
import 'calibration_screen.dart';
import 'connect_screen.dart';
import 'result_screen.dart';

enum _Phase { ready, running, finishing }

/// One test (spec 5.2 / Ö4): the fixed phone camera watches the robot's QR code from the
/// side; the robot sends charge, tilt and battery. "Testi Başlat" stamps the start time and starts the video;
/// motion and direction are detected from the camera and shown live; the test ends with
/// "Testi Bitir" or its automatic end condition, is evaluated, and is sealed as a record.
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
  late Calibration _cal;
  CameraSession _cam = CameraSession();
  final _qr = QrTracker();
  final _scale = ScaleFilter();

  _Phase _phase = _Phase.ready;
  ExpectedMove _expected = ExpectedMove.forward;
  final _watch = Stopwatch();
  DateTime? _startedAt;
  bool _recording = false;
  TaskEvaluator? _eval;
  MotionAnalyzer _analyzer = MotionAnalyzer(const AppSettings());
  MotionSnapshot _motion = const MotionSnapshot();
  RobotPose? _pose;
  double? _lastSeenT, _lastStationT;
  int _dockRequests = 0;
  final _clock = Stopwatch()..start();
  StreamSubscription<Telemetry>? _sub;
  Timer? _ticker;
  final List<Map<String, dynamic>> _telLog = [];
  final List<List<num?>> _track = [];
  final List<Offset> _trail = [];

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
    _link = context.read<RobotLink>();
    _settings = context.read<SettingsStore>().value;
    _store = context.read<RecordStore>();
    _cal = context.read<CalibrationStore>().value;
    _analyzer = MotionAnalyzer(_settings);
    _sub = _link.telemetryStream.listen(_onTelemetry);
    WakelockPlus.enable();
    _openCamera();
  }

  Future<void> _openCamera() async {
    _cam = CameraSession()
      ..onFrame = _onFrame
      ..addListener(_refresh);
    setState(() {});
    await _cam.init(highResolution: _settings.highResolution);
    await _cam.startStream();
  }

  Future<void> _closeCamera() async {
    _cam.removeListener(_refresh);
    _cam.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _sub?.cancel();
    _closeCamera();
    _qr.close();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    super.dispose();
  }

  double get _t => _watch.elapsedMicroseconds / 1e6;

  /// Şarj etme and Bütünleşik görev use the camera only; the robot just gets the dock command.
  bool get _cameraOnly => widget.task == TaskType.charging || widget.task == TaskType.integrated;
  bool get _running => _phase == _Phase.running;

  // ---------- Camera ----------

  Future<void> _onFrame(CameraImage img, int rotation) async {
    if (!mounted || _phase == _Phase.finishing) return;
    var found = await _qr.scan(img, rotation);
    if (!mounted || _phase == _Phase.finishing) return;
    if (_cal.flip180) found = {for (final e in found.entries) e.key: e.value.rotated180()};
    final t = _running ? _t : _clock.elapsedMicroseconds / 1e6;
    final pose = RobotPose.fromQr(t, found, _cal, _scale);
    // Tilt: from the camera when the robot code is visible, otherwise from the robot.
    final tilt = pose.tiltDeg ?? (!_cameraOnly && _link.telemetryFresh ? _link.latest?.tilt : null);
    final m = _analyzer.update(pose, tilt);
    if (pose.visible) _lastSeenT = t;
    if (pose.stationVisible) _lastStationT = t;
    if (_running) {
      _eval!.addPose(pose, m);
      final p = m.position;
      _track.add([
        _r(t),
        p == null ? null : _r(p.dx),
        p == null ? null : _r(p.dy),
        pose.heading == null ? null : _r(pose.heading!),
        m.state.index,
        m.dir.index,
        pose.tiltDeg == null ? null : _r(pose.tiltDeg!),
      ]);
      final c = pose.centerImg;
      if (c != null) {
        _trail.add(c);
        if (_trail.length > 300) _trail.removeAt(0);
      }
    }
    setState(() {
      _pose = pose;
      _motion = m;
    });
  }

  bool _seenRecently(double? last) {
    if (last == null) return false;
    final now = _running ? _t : _clock.elapsedMicroseconds / 1e6;
    return now - last <= 1.0;
  }

  bool get _robotVisible => _seenRecently(_lastSeenT);
  bool get _stationVisible => _seenRecently(_lastStationT);

  // ---------- Telemetry ----------

  void _onTelemetry(Telemetry tel) {
    if (!_running || _cameraOnly) return;
    final t = _t;
    _eval!.addTelemetry(t, tel);
    _telLog.add(tel.toLogJson(t));
  }

  // ---------- Start / finish ----------

  Future<void> _start() async {
    _analyzer = MotionAnalyzer(_settings);
    _eval = TaskEvaluator(
      task: widget.task,
      settings: _settings,
      expected: widget.task == TaskType.direction ? _expected : null,
      stationFloor: _cal.stationFloor,
      // Box and turn measurement are not available with the side codes yet.
      boxMarkerConfigured: false,
      headingMarkersConfigured: false,
    );
    _telLog.clear();
    _track.clear();
    _trail.clear();
    _scale.reset();
    _dockRequests = 0;
    if (_settings.recordVideo) _recording = await _cam.startRecording();
    _startedAt = DateTime.now();
    _watch
      ..reset()
      ..start();
    _link.resetGapMonitor();
    final seed = _link.latest;
    if (!_cameraOnly && seed != null && _link.telemetryFresh) {
      _eval!.addTelemetry(0, seed); // state at t = 0
      _telLog.add(seed.toLogJson(0));
    }
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_running) return;
      final reason = _eval!.autoFinishReason(_t);
      if (reason != null) {
        _finish(reason, auto: true);
      } else {
        setState(() {});
      }
    });
    _link.send({'t': 'test', 'ev': 'start', 'task': widget.task.name});
    setState(() => _phase = _Phase.running);
  }

  /// Optional: asks the robot to drive to the station and latch on its own. Not sent
  /// automatically: by default the app only watches. The request is logged in the record.
  Future<void> _sendDockRequest() async {
    if (!_link.isConnected) return;
    await _link.command('dock');
    _dockRequests++;
    if (_running) _eval?.events.add({'t': _r(_t), 'event': 'dock_request'});
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Otonom yerleşme komutu gönderildi'), duration: Duration(seconds: 2)),
      );
      setState(() {});
    }
  }

  Future<void> _finish(String reason, {bool auto = false, bool aborted = false}) async {
    if (!_running) return;
    setState(() => _phase = _Phase.finishing);
    _ticker?.cancel();
    final t = _t;
    _watch.stop();
    File? video;
    if (_recording) video = await _cam.stopRecording();
    final maxGap = math.max(_link.maxGapS, _link.currentGapS);
    final result = _eval!.finish(t, maxLinkGapS: maxGap, linkLostAtEnd: !_link.isConnected);
    final criteria = [
      if (aborted) const Criterion('Test tamamlandı', false, 'Kullanıcı testi iptal etti'),
      if (_settings.recordVideo)
        Criterion('Video kaydı', video != null, video != null ? 'Kaydedildi' : 'Video kaydedilemedi', required: false),
      ...result.criteria,
    ];
    final passed = criteria.where((c) => c.required).every((c) => c.passed);
    _link.send({'t': 'test', 'ev': 'end', 'task': widget.task.name, 'pass': passed});
    final st = _cal.stationFloor;

    final rec = await _store.append({
      'schema': 3,
      'app': 'robot_monitor 1.1.0',
      'task': widget.task.name,
      'params': {
        if (widget.task == TaskType.direction) 'expected': _expected.name,
        if (st != null) 'station': [_r(st.dx), _r(st.dy)],
        'qrSizeM': _cal.qrSizeM,
      },
      'startedAtMs': _startedAt!.millisecondsSinceEpoch,
      'startedAtIso': _startedAt!.toIso8601String(),
      'endedAtMs': DateTime.now().millisecondsSinceEpoch,
      'durationS': _r(t),
      'endReason': reason,
      'autoFinished': auto,
      'dockRequests': _dockRequests,
      'aborted': aborted,
      'verdict': passed ? 'GECTI' : 'KALDI',
      'criteria': [for (final c in criteria) c.toJson()],
      'metrics': [
        for (final m in result.metrics) [m.key, m.value],
      ],
      'telemetry': _telLog,
      'events': _eval!.events,
      'track': _track,
      'trackColumns': ['t', 'x', 'y', 'heading', 'state', 'dir', 'camTilt'],
      'calibration': _cal.toJson(),
      'link': {
        'kind': _link.config?.kind.name,
        'endpoint': _link.config?.summary,
        'maxGapS': _r(maxGap),
        'dropouts': _link.dropouts,
      },
      'settings': _settings.toJson(),
    }, videoTemp: video);
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(builder: (_) => ResultScreen(record: rec, justFinished: true)),
    );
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

  Future<void> _openCalibration() async {
    await _closeCamera();
    if (!mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const CalibrationScreen()));
    if (!mounted) return;
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
    _cal = context.read<CalibrationStore>().value;
    _scale.reset();
    _lastSeenT = null;
    _lastStationT = null;
    await _openCamera();
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    context.watch<RobotLink>();
    return PopScope(
      canPop: _phase == _Phase.ready,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _running) _confirmAbort();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Row(
            children: [
              Expanded(child: _cameraArea()),
              Container(
                width: 320,
                color: Theme.of(context).scaffoldBackgroundColor,
                child: Column(
                  children: [
                    _header(),
                    Expanded(child: _phase == _Phase.ready ? _readyPanel() : _runningPanel()),
                    Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 12), child: _bottomButton()),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cameraArea() {
    return Stack(
      children: [
        Positioned.fill(
          child: TrackingView(session: _cam, calibration: _cal, pose: _pose, trail: _trail),
        ),
        Positioned(
          left: 12,
          top: 12,
          child: _chip(
            _running || _phase == _Phase.finishing
                ? '${_recording ? '● KAYIT  ' : ''}${_fmt(_t)}'
                : (_robotVisible ? 'Robot kodu okunuyor' : 'Robot kodu aranıyor…'),
            _running ? (_recording ? Colors.red : Colors.black54) : (_robotVisible ? passColor : Colors.black54),
          ),
        ),
      ],
    );
  }

  Widget _chip(String text, Color bg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(color: bg.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(20)),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w700,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    ),
  );

  Widget _header() {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => _running ? _confirmAbort() : (_phase == _Phase.ready ? Navigator.pop(context) : null),
          ),
          Icon(widget.task.icon, size: 20, color: t.colorScheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(widget.task.title, style: t.textTheme.titleMedium, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  List<(bool ok, String text, bool blocking)> _checks() {
    final task = widget.task;
    return [
      if (_cameraOnly)
        (_link.isConnected, 'Robot bağlı (yalnız otonom komut göndermek için)', false)
      else ...[
        (_link.isConnected, 'Robot bağlı', true),
        (_link.telemetryFresh, 'Şarj, eğim ve pil bilgisi geliyor', true),
      ],
      (_cam.isReady, 'Kamera açık', true),
      (_cal.hasStation, 'Kamera kurulumu yapıldı (istasyon konumu)', true),
      (_robotVisible, 'Robot QR kodu okunuyor', true),
      if (_cameraOnly) ...[
        (_stationVisible, 'İstasyon QR kodu okunuyor', true),
        (_cal.hasDock, 'Şarj konumu kaydedildi', true),
      ],
      if (task == TaskType.direction && _expected.isTurn) (false, 'Dönüş ölçümü henüz yok (yan QR ile)', false),
      (_settings.recordVideo, 'Video kaydı açık', false),
    ];
  }

  Widget _readyPanel() {
    final t = Theme.of(context);
    final checks = _checks();
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      children: [
        Text('Başarı ölçütü', style: t.textTheme.labelMedium),
        Text(widget.task.metric, style: t.textTheme.titleSmall),
        const SizedBox(height: 6),
        Text(widget.task.description, style: t.textTheme.bodySmall),
        if (widget.task == TaskType.direction) ...[
          const SizedBox(height: 10),
          Text('Eldivenle verilecek komut', style: t.textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in ExpectedMove.values)
                ChoiceChip(
                  avatar: Icon(m.icon, size: 16),
                  label: Text(m.label),
                  selected: _expected == m,
                  onSelected: (_) => setState(() => _expected = m),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        for (final c in checks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Icon(
                  c.$1 ? Icons.check_circle : (c.$3 ? Icons.cancel : Icons.error_outline),
                  size: 18,
                  color: c.$1 ? passColor : (c.$3 ? failColor : Colors.orange),
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(c.$2, style: t.textTheme.bodyMedium)),
              ],
            ),
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('Kamera kurulumu'),
                onPressed: _openCalibration,
              ),
            ),
            if (!_link.isConnected) ...[
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.link, size: 18),
                  label: const Text('Bağlan'),
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ConnectScreen())),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _runningPanel() {
    final t = Theme.of(context);
    final tel = _link.latest;
    final elapsed = _t;
    final gap = math.max(_link.maxGapS, _link.currentGapS);
    final progress = widget.task == TaskType.staticBalance ? (elapsed / Spec.staticBalanceS).clamp(0.0, 1.0) : null;
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      children: [
        Center(
          child: Text(
            _fmt(elapsed),
            style: t.textTheme.displaySmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        if (progress != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: LinearProgressIndicator(value: progress, minHeight: 6, borderRadius: BorderRadius.circular(3)),
          ),
        Center(
          child: Text(_phase == _Phase.finishing ? 'Değerlendiriliyor…' : 'Test sürüyor', style: t.textTheme.bodySmall),
        ),
        const SizedBox(height: 6),
        MotionCard(motion: _motion, margin: EdgeInsets.zero, compact: true),
        const SizedBox(height: 6),
        if (_cameraOnly)
          StatTile(
            label: 'Eğim (kamera)',
            value: _pose?.tiltDeg == null ? '—' : '${_pose!.tiltDeg!.toStringAsFixed(1)}°',
            icon: Icons.straighten,
            color: (_pose?.tiltDeg?.abs() ?? 0) >= _settings.recoverAngleDeg ? Colors.orange : null,
          )
        else
          Row(
            children: [
              Expanded(
                child: StatTile(
                  label: 'Şarj',
                  value: tel == null ? '—' : (tel.charging ? 'Var' : 'Yok'),
                  icon: Icons.bolt,
                  color: tel?.charging == true ? passColor : null,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: StatTile(
                  label: 'Eğim',
                  value: tel?.tilt == null ? '—' : '${tel!.tilt!.toStringAsFixed(1)}°',
                  icon: Icons.straighten,
                  color: (tel?.tilt?.abs() ?? 0) >= _settings.recoverAngleDeg ? Colors.orange : null,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: StatTile(
                  label: 'Pil',
                  value: batteryText(tel?.battery),
                  icon: batteryIcon(tel?.battery, tel?.charging ?? false),
                ),
              ),
            ],
          ),
        const SizedBox(height: 6),
        if (_eval != null)
          for (final e in _eval!.liveMetrics(elapsed))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(child: Text(e.key, style: t.textTheme.bodyMedium)),
                  Text(e.value, style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                ],
              ),
            ),
        const SizedBox(height: 4),
        if (!_cameraOnly)
          Row(
            children: [
              Icon(Icons.wifi_tethering, size: 16, color: gap > Spec.maxLinkGapS ? failColor : passColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${_link.rateHz.toStringAsFixed(1)} Hz · en uzun kesinti ${gap.toStringAsFixed(1)} sn',
                  style: t.textTheme.bodySmall?.copyWith(color: gap > Spec.maxLinkGapS ? failColor : null),
                ),
              ),
            ],
          ),
        Row(
          children: [
            Icon(
              _robotVisible ? Icons.videocam : Icons.videocam_off,
              size: 16,
              color: _robotVisible ? passColor : Colors.orange,
            ),
            const SizedBox(width: 6),
            Text(_robotVisible ? 'Robot kodu okunuyor' : 'Robot kodu okunamıyor', style: t.textTheme.bodySmall),
          ],
        ),
        if (_cameraOnly) ...[
          const SizedBox(height: 8),
          _dockButton(),
        ],
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _dockButton() => SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          icon: const Icon(Icons.ev_station),
          label: Text(_dockRequests == 0 ? 'Otonom yerleşme komutu gönder' : 'Komutu tekrar gönder ($_dockRequests)'),
          onPressed: _link.isConnected && _phase != _Phase.finishing ? _sendDockRequest : null,
        ),
      );

  Widget _bottomButton() {
    switch (_phase) {
      case _Phase.ready:
        final canStart = _checks().where((c) => c.$3).every((c) => c.$1);
        return SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              backgroundColor: passColor,
            ),
            icon: const Icon(Icons.play_arrow_rounded, size: 26),
            label: const Text('Testi Başlat', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            onPressed: canStart ? _start : null,
          ),
        );
      case _Phase.running:
        return SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              backgroundColor: failColor,
            ),
            icon: const Icon(Icons.stop_rounded, size: 26),
            label: const Text('Testi Bitir', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            onPressed: () => _finish('Kullanıcı testi bitirdi'),
          ),
        );
      case _Phase.finishing:
        return const SizedBox(height: 52, child: Center(child: CircularProgressIndicator()));
    }
  }

  static String _fmt(double s) {
    final m = s ~/ 60;
    return '${m.toString().padLeft(2, '0')}:${(s - m * 60).toStringAsFixed(1).padLeft(4, '0')}';
  }
}

double _r(double x) => (x * 1000).roundToDouble() / 1000;
