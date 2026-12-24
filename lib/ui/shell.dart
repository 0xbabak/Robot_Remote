import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../link/robot_link.dart';
import 'screens/connect_screen.dart';
import 'screens/control_tab.dart';
import 'screens/dashboard_tab.dart';
import 'screens/settings_screen.dart';
import 'screens/tests_tab.dart';
import 'widgets/common.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _tab = 0;

  Future<void> _confirmDisconnect(BuildContext context) async {
    final link = context.read<RobotLink>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Bağlantı kesilsin mi?'),
        content: Text('${link.config?.summary ?? 'Robot'} ile bağlantı kapatılır. Robota DUR komutu gönderilir.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Bağlantıyı kes')),
        ],
      ),
    );
    if (ok != true) return;
    await link.command('stop');
    await link.disconnect();
  }
  static const _titles = ['Robot Paneli', 'Manuel Kontrol', 'Testler'];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_titles[_tab], style: const TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          const ConnectionPill(),
          if (context.watch<RobotLink>().state != LinkState.disconnected)
            IconButton(
              tooltip: 'Bağlantıyı kes',
              icon: const Icon(Icons.link_off),
              onPressed: () => _confirmDisconnect(context),
            ),
          IconButton(
            tooltip: 'Ayarlar',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen())),
          ),
        ],
      ),
      body: IndexedStack(index: _tab, children: const [DashboardTab(), ControlTab(), TestsTab()]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard), label: 'Panel'),
          NavigationDestination(icon: Icon(Icons.gamepad_outlined), selectedIcon: Icon(Icons.gamepad), label: 'Kontrol'),
          NavigationDestination(icon: Icon(Icons.fact_check_outlined), selectedIcon: Icon(Icons.fact_check), label: 'Testler'),
        ],
      ),
    );
  }
}

/// Compact connection indicator; tap to open the connection screen.
class ConnectionPill extends StatelessWidget {
  const ConnectionPill({super.key});

  @override
  Widget build(BuildContext context) {
    final link = context.watch<RobotLink>();
    final (color, text) = switch (link.state) {
      LinkState.connected => link.telemetryFresh ? (passColor, 'Bağlı') : (Colors.orange, 'Veri yok'),
      LinkState.disconnected => (Colors.grey, 'Bağlan'),
      _ => (Colors.orange, 'Bağlanıyor'),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Material(
        color: color.withValues(alpha: 0.12),
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ConnectScreen())),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.circle, size: 10, color: color),
              const SizedBox(width: 6),
              Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Placeholder shown on tabs that need a robot connection.
class NotConnected extends StatelessWidget {
  const NotConnected({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.link_off, size: 64, color: t.colorScheme.outline),
          const SizedBox(height: 12),
          Text('Robota bağlı değil', style: t.textTheme.titleLarge),
          const SizedBox(height: 6),
          Text(message, textAlign: TextAlign.center, style: t.textTheme.bodyMedium),
          const SizedBox(height: 20),
          FilledButton.icon(
            icon: const Icon(Icons.link),
            label: const Text('Bağlan'),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ConnectScreen())),
          ),
        ]),
      ),
    );
  }
}
