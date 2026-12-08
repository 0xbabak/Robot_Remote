import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../link/robot_link.dart';
import '../../models/settings.dart';
import '../shell.dart';
import '../widgets/common.dart';

class DashboardTab extends StatelessWidget {
  const DashboardTab({super.key});

  @override
  Widget build(BuildContext context) {
    final link = context.watch<RobotLink>();
    if (link.state == LinkState.disconnected) {
      return const NotConnected(message: 'Pil, şarj, eğim ve sensör bilgilerini görmek için robota bağlanın.');
    }
    final settings = context.watch<SettingsStore>().value;
    final tel = link.latest;
    final t = Theme.of(context);
    final recent = link.history.length > 60 ? link.history.sublist(link.history.length - 60) : link.history;

    return ListView(padding: const EdgeInsets.only(top: 4, bottom: 24), children: [
      MotionCard(motion: link.motion),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.9,
          children: [
            StatTile(
              label: 'Pil',
              value: batteryText(tel?.battery),
              icon: batteryIcon(tel?.battery, tel?.charging ?? false),
              sub: tel?.voltage != null ? '${tel!.voltage!.toStringAsFixed(2)} V' : null,
            ),
            StatTile(
              label: 'Şarj',
              value: tel == null ? '—' : (tel.charging ? 'Şarj oluyor' : 'Şarj yok'),
              icon: Icons.bolt,
              color: tel?.charging == true ? passColor : null,
            ),
            StatTile(
              label: 'Mesafe sensörü',
              value: tel?.distanceCm == null ? '—' : '${tel!.distanceCm!.toStringAsFixed(0)} cm',
              icon: Icons.social_distance,
              sub: tel?.distanceCm != null && tel!.distanceCm! <= settings.dockDistanceCm ? 'İstasyonda' : null,
            ),
            StatTile(
              label: 'IR istasyon (38 kHz)',
              value: tel?.irText ?? '—',
              icon: Icons.sensors,
              color: tel?.irCentered == true ? passColor : (tel?.irSeen == true ? Colors.orange : null),
            ),
            StatTile(
              label: 'Yön (IMU)',
              value: tel?.yawDeg == null ? '—' : '${tel!.yawDeg!.toStringAsFixed(0)}°',
              icon: Icons.explore_outlined,
            ),
            StatTile(
              label: 'İlaç kutusu',
              value: tel?.boxPresent == null ? '—' : (tel!.boxPresent! ? 'Yerinde' : 'Yok'),
              icon: Icons.medication_outlined,
              color: tel?.boxPresent == false ? failColor : null,
            ),
          ],
        ),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Eğim', style: t.textTheme.titleMedium),
            const SizedBox(height: 8),
            Center(child: TiltGauge(tilt: tel?.tilt, fallAngle: settings.fallAngleDeg, size: 180)),
            const SizedBox(height: 8),
            Sparkline(values: [for (final h in recent) h.tilt ?? 0.0]),
          ]),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Text(
          '${link.config?.summary ?? ''} · ${link.rateHz.toStringAsFixed(1)} Hz'
          '${link.latencyMs != null ? ' · ${link.latencyMs!.toStringAsFixed(0)} ms' : ''}'
          ' · son veri ${link.currentGapS.toStringAsFixed(1)} sn önce',
          style: t.textTheme.bodySmall,
          textAlign: TextAlign.center,
        ),
      ),
      if (link.simulator != null) const _SimulatorCard(),
    ]);
  }
}

class _SimulatorCard extends StatelessWidget {
  const _SimulatorCard();

  @override
  Widget build(BuildContext context) {
    final sim = context.watch<RobotLink>().simulator!;
    return Card(
      color: Theme.of(context).colorScheme.tertiaryContainer.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Simülatör', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton(onPressed: sim.push, child: const Text('Robotu it')),
            OutlinedButton(onPressed: sim.toggleBox, child: Text(sim.boxPresent ? 'Kutuyu düşür' : 'Kutuyu koy')),
          ]),
        ]),
      ),
    );
  }
}
