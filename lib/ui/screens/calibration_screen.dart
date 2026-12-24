import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../analysis/motion.dart';
import '../../models/calibration.dart';
import '../../models/settings.dart';
import '../../report/qr_sheet.dart';
import '../../vision/camera_session.dart';
import '../../vision/qr_geometry.dart';
import '../../vision/qr_tracker.dart';
import '../widgets/common.dart';
import '../widgets/tracking_overlay.dart';

/// Camera setup for the side view: checks that both QR codes are readable, remembers
/// the station position, the docking position and the upright (zero) tilt.
class CalibrationScreen extends StatefulWidget {
  const CalibrationScreen({super.key});

  @override
  State<CalibrationScreen> createState() => _CalibrationScreenState();
}

class _CalibrationScreenState extends State<CalibrationScreen> {
  final _cam = CameraSession();
  final _qr = QrTracker();
  final _scale = ScaleFilter();
  late Calibration _cal;
  late final TextEditingController _size;
  Map<QrRole, QrSighting> _found = const {};
  RobotPose? _pose;
  final List<double> _rawTilts = [];
  String? _msg;
  bool _msgIsError = false;
  bool _printing = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
    _cal = context.read<CalibrationStore>().value;
    _size = TextEditingController(text: (_cal.qrSizeM * 100).toStringAsFixed(1));
    _cam.onFrame = _onFrame;
    _cam.addListener(_refresh);
    _start();
  }

  Future<void> _start() async {
    await _cam.init(highResolution: context.read<SettingsStore>().value.highResolution);
    await _cam.startStream();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _onFrame(CameraImage img, int rotation) async {
    var found = await _qr.scan(img, rotation);
    if (!mounted) return;
    if (_cal.flip180) found = {for (final e in found.entries) e.key: e.value.rotated180()};
    final cal = _cal.copyWith(qrSizeM: _sizeM ?? _cal.qrSizeM);
    final pose = RobotPose.fromQr(0, found, cal, _scale);
    final robot = found[QrRole.robot];
    if (robot != null) {
      _rawTilts.add(cal.sideView.rawTiltDeg(robot, station: found[QrRole.station]));
      if (_rawTilts.length > 15) _rawTilts.removeAt(0);
    }
    setState(() {
      _found = found;
      _pose = pose;
    });
  }

  @override
  void dispose() {
    _cam.removeListener(_refresh);
    _cam.dispose();
    _qr.close();
    _size.dispose();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    super.dispose();
  }

  double? get _sizeM {
    final v = double.tryParse(_size.text.replaceAll(',', '.'));
    return (v != null && v >= 1 && v <= 30) ? v / 100 : null;
  }

  void _say(String m, {bool error = false}) => setState(() {
        _msg = m;
        _msgIsError = error;
      });

  void _saveStation() {
    final s = _found[QrRole.station];
    if (s == null) return _say('İstasyon kodu görünmüyor', error: true);
    final c = s.center;
    setState(() => _cal = _cal.copyWith(stationCenter: Offset(c.dx / s.frame.width, c.dy / s.frame.height)));
    _say('İstasyon konumu kaydedildi');
  }

  void _saveDock() {
    final r = _found[QrRole.robot], s = _found[QrRole.station];
    if (r == null || s == null) return _say('Robot ve istasyon kodu birlikte görünmeli', error: true);
    final view = _cal.copyWith(qrSizeM: _sizeM ?? _cal.qrSizeM).sideView;
    final c = s.center;
    setState(() => _cal = _cal.copyWith(
          dockOffsetM: view.positionM(r, c),
          stationCenter: Offset(c.dx / s.frame.width, c.dy / s.frame.height),
        ));
    _say('Şarj konumu kaydedildi: istasyon kodundan ${(_cal.dockOffsetM! * 100).toStringAsFixed(1)} cm');
  }

  void _zeroTilt() {
    if (_rawTilts.length < 5) return _say('Robot kodu birkaç kare boyunca görünmeli', error: true);
    final avg = _rawTilts.reduce((a, b) => a + b) / _rawTilts.length;
    setState(() => _cal = _cal.copyWith(tiltOffsetDeg: avg));
    _say('Dik konum kaydedildi (düzeltme ${avg.toStringAsFixed(1)}°)');
  }

  Future<void> _print() async {
    final size = _sizeM;
    if (size == null) return _say('Kod boyutu 1–30 cm olmalı', error: true);
    setState(() => _printing = true);
    try {
      final f = await buildQrSheet(size);
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'application/pdf')], subject: 'QR kodları'));
    } catch (e) {
      _say('PDF oluşturulamadı: $e', error: true);
    }
    if (mounted) setState(() => _printing = false);
  }

  Future<void> _save() async {
    final size = _sizeM;
    if (size == null) return _say('Kod boyutu 1–30 cm olmalı', error: true);
    var c = _cal.copyWith(qrSizeM: size);
    final s = _found[QrRole.station];
    if (s != null) c = c.copyWith(stationCenter: Offset(s.center.dx / s.frame.width, s.center.dy / s.frame.height));
    await context.read<CalibrationStore>().save(c);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final robot = _found[QrRole.robot], station = _found[QrRole.station];
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Row(children: [
          Expanded(child: TrackingView(session: _cam, calibration: _cal, pose: _pose)),
          Container(
            width: 330,
            color: t.scaffoldBackgroundColor,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
                child: Row(children: [
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  Expanded(child: Text('Kamera kurulumu', style: t.textTheme.titleMedium)),
                  Text('${_cam.fps.toStringAsFixed(0)} kare/sn', style: t.textTheme.bodySmall),
                ]),
              ),
              Expanded(
                child: ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  Text(
                    'Telefonu robotun yanına, yaklaşık 75 cm uzağa sabitleyin. Robot kodu robotun kameraya bakan '
                    'yanında, istasyon kodu istasyonda olmalı.',
                    style: t.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  _codeStatus('Robot kodu', robot),
                  _codeStatus('İstasyon kodu', station),
                  if (_qr.foreignCodes > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text('${_qr.foreignCodes} başka QR kodu görüldü ve yok sayıldı',
                          style: t.textTheme.bodySmall?.copyWith(color: Colors.orange.shade800)),
                    ),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: TextField(
                        controller: _size,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'Basılı kod boyu (cm)',
                          helperText: 'Siyah karenin bir kenarı',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (_) => setState(() => _scale.reset()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _printing ? null : _print,
                      icon: const Icon(Icons.print, size: 18),
                      label: const Text('Yazdır'),
                    ),
                  ]),
                  const SizedBox(height: 10),
                  Text('Robotun önü görüntüde hangi tarafta?', style: t.textTheme.labelLarge),
                  const SizedBox(height: 4),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, icon: Icon(Icons.arrow_back), label: Text('Solda')),
                      ButtonSegment(value: true, icon: Icon(Icons.arrow_forward), label: Text('Sağda')),
                    ],
                    selected: {_cal.forwardIsRight},
                    onSelectionChanged: (s) => setState(() => _cal = _cal.copyWith(forwardIsRight: s.first)),
                  ),
                  const SizedBox(height: 10),
                  _step(
                    '1. İstasyon konumu',
                    _cal.hasStation ? 'Kaydedildi' : 'Kaydedilmedi',
                    _cal.hasStation,
                    'Kaydet',
                    station == null ? null : _saveStation,
                  ),
                  _step(
                    '2. Şarj konumu',
                    _cal.hasDock
                        ? 'İstasyon kodundan ${(_cal.dockOffsetM! * 100).toStringAsFixed(1)} cm'
                        : 'Robotu şarja oturtup kaydedin',
                    _cal.hasDock,
                    'Kaydet',
                    robot == null || station == null ? null : _saveDock,
                  ),
                  _step(
                    '3. Dik konum (eğim sıfırı)',
                    'Robot dik dururken kaydedin · şu an ${_pose?.tiltDeg?.toStringAsFixed(1) ?? '—'}°',
                    _cal.tiltOffsetDeg != 0,
                    'Sıfırla',
                    robot == null ? null : _zeroTilt,
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Görüntüyü 180° çevir'),
                    subtitle: const Text('Telefon ters takılıysa'),
                    value: _cal.flip180,
                    onChanged: (v) => setState(() => _cal = _cal.copyWith(flip180: v)),
                  ),
                  if (_msg != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(_msg!, style: TextStyle(color: _msgIsError ? t.colorScheme.error : passColor)),
                    ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(onPressed: _save, icon: const Icon(Icons.check), label: const Text('Kaydet')),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _codeStatus(String name, QrSighting? s) {
    final t = Theme.of(context);
    final px = s?.sidePx;
    final small = px != null && px < 60;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        Icon(
          s == null ? Icons.cancel : (small ? Icons.error_outline : Icons.check_circle),
          size: 18,
          color: s == null ? failColor : (small ? Colors.orange : passColor),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            s == null
                ? '$name görünmüyor'
                : '$name okunuyor · ${px!.toStringAsFixed(0)} px${small ? ' (küçük, yaklaştırın)' : ''}',
            style: t.textTheme.bodyMedium,
          ),
        ),
      ]),
    );
  }

  Widget _step(String title, String sub, bool done, String action, VoidCallback? onPressed) => Card(
        margin: const EdgeInsets.only(bottom: 6),
        child: ListTile(
          dense: true,
          leading: Icon(done ? Icons.check_circle : Icons.radio_button_unchecked, color: done ? passColor : Colors.grey),
          title: Text(title),
          subtitle: Text(sub),
          trailing: TextButton(onPressed: onPressed, child: Text(action)),
        ),
      );
}
