import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../link/robot_link.dart';
import '../shell.dart';
import '../widgets/common.dart';

/// Hold-to-drive control pad. While a direction is held the command is repeated
/// every 200 ms; releasing sends "stop". The robot should stop by itself if no
/// command arrives for ~500 ms (safety watchdog on the robot side).
class ControlTab extends StatefulWidget {
  const ControlTab({super.key});

  @override
  State<ControlTab> createState() => _ControlTabState();
}

class _ControlTabState extends State<ControlTab> {
  String? _active;
  Timer? _repeat;

  void _press(String cmd) {
    final link = context.read<RobotLink>();
    HapticFeedback.selectionClick();
    _repeat?.cancel();
    setState(() => _active = cmd);
    link.command(cmd);
    _repeat = Timer.periodic(const Duration(milliseconds: 200), (_) => link.command(cmd));
  }

  void _release() {
    if (_active == null) return;
    _repeat?.cancel();
    _repeat = null;
    setState(() => _active = null);
    context.read<RobotLink>().command('stop');
  }

  void _stop() {
    HapticFeedback.heavyImpact();
    _repeat?.cancel();
    setState(() => _active = null);
    context.read<RobotLink>().command('stop');
  }

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final link = context.watch<RobotLink>();
    if (link.state == LinkState.disconnected) {
      return const NotConnected(message: 'Robotu manuel sürmek için önce bağlanın.');
    }
    final tel = link.latest;
    final t = Theme.of(context);

    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(children: [
          Expanded(child: _MiniStat(Icons.battery_std, batteryText(tel?.battery))),
          Expanded(child: _MiniStat(Icons.straighten, tel?.tilt == null ? '—' : '${tel!.tilt!.toStringAsFixed(1)}°')),
          Expanded(
              child: _MiniStat(Icons.social_distance, tel?.distanceCm == null ? '—' : '${tel!.distanceCm!.toStringAsFixed(0)} cm')),
          Expanded(child: _MiniStat(Icons.sensors, tel?.irText ?? '—')),
        ]),
      ),
      MotionCard(motion: link.motion),
      const SizedBox(height: 16),
      Center(
        child: SizedBox(
          width: 300,
          height: 300,
          child: Stack(children: [
            Align(alignment: Alignment.topCenter, child: _pad('fwd', Icons.keyboard_arrow_up_rounded, 'İleri')),
            Align(alignment: Alignment.bottomCenter, child: _pad('back', Icons.keyboard_arrow_down_rounded, 'Geri')),
            Align(alignment: Alignment.centerLeft, child: _pad('left', Icons.rotate_left_rounded, 'Sola dön')),
            Align(alignment: Alignment.centerRight, child: _pad('right', Icons.rotate_right_rounded, 'Sağa dön')),
            Align(
              alignment: Alignment.center,
              child: SizedBox(
                width: 92,
                height: 92,
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: failColor, shape: const CircleBorder(), padding: EdgeInsets.zero),
                  onPressed: _stop,
                  child: const Text('DUR', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                ),
              ),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      Center(
        child: Text(_active == null ? 'Sürmek için yön tuşuna basılı tutun' : 'Komut gönderiliyor…',
            style: t.textTheme.bodySmall),
      ),
      const SizedBox(height: 20),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: FilledButton.tonalIcon(
          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
          icon: const Icon(Icons.ev_station),
          label: const Text('İstasyona git (otonom şarj)', style: TextStyle(fontSize: 16)),
          onPressed: tel?.charging == true
              ? null
              : () {
                  HapticFeedback.mediumImpact();
                  link.command('dock');
                },
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline, size: 16, color: t.colorScheme.outline),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Manuel kontrol geliştirme ve gösterim içindir. Puanlanan testlerde komutlar yalnızca eldivenden verilir.',
              style: t.textTheme.bodySmall,
            ),
          ),
        ]),
      ),
    ]);
  }

  Widget _pad(String cmd, IconData icon, String tooltip) {
    final active = _active == cmd;
    final cs = Theme.of(context).colorScheme;
    return Listener(
      onPointerDown: (_) => _press(cmd),
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: Tooltip(
        message: tooltip,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          width: 96,
          height: 96,
          decoration: BoxDecoration(
            color: active ? cs.primary : Colors.white,
            shape: BoxShape.circle,
            boxShadow: [
              if (!active) BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 10, offset: const Offset(0, 3)),
            ],
          ),
          child: Icon(icon, size: 52, color: active ? cs.onPrimary : cs.primary),
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat(this.icon, this.value);
  final IconData icon;
  final String value;

  @override
  Widget build(BuildContext context) => Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, size: 16, color: Theme.of(context).colorScheme.outline),
        const SizedBox(width: 4),
        Flexible(child: Text(value, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
      ]);
}
