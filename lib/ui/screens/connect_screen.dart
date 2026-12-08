import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../../link/robot_link.dart';
import '../../link/transport.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  LinkKind _kind = LinkKind.websocket;
  final _host = TextEditingController(text: '192.168.4.1');
  final _port = TextEditingController(text: '81');
  bool _busy = false;
  String? _error;

  List<ScanResult> _scan = [];
  StreamSubscription<List<ScanResult>>? _scanSub;
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    final cfg = context.read<RobotLink>().config;
    if (cfg != null) {
      _kind = cfg.kind;
      _host.text = cfg.host;
      _port.text = '${cfg.port}';
    }
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    if (_scanning) FlutterBluePlus.stopScan();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _connect(LinkConfig cfg) async {
    final link = context.read<RobotLink>();
    setState(() {
      _busy = true;
      _error = null;
    });
    if (_scanning) await FlutterBluePlus.stopScan();
    await link.connect(cfg);
    if (!mounted) return;
    setState(() => _busy = false);
    if (link.state == LinkState.connected) {
      Navigator.pop(context);
    } else {
      setState(() => _error = link.lastError ?? 'Bağlanılamadı');
    }
  }

  Future<void> _startScan() async {
    setState(() {
      _error = null;
      _scan = [];
    });
    if (Platform.isAndroid) {
      final res = await [Permission.bluetoothScan, Permission.bluetoothConnect, Permission.locationWhenInUse].request();
      final denied = res.entries.where((e) => e.key != Permission.locationWhenInUse && !e.value.isGranted);
      if (denied.isNotEmpty) {
        setState(() => _error = 'Bluetooth izinleri verilmedi');
        return;
      }
    }
    if (await FlutterBluePlus.isSupported == false) {
      setState(() => _error = 'Bu cihaz Bluetooth LE desteklemiyor');
      return;
    }
    if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) {
      if (Platform.isAndroid) {
        try {
          await FlutterBluePlus.turnOn();
        } catch (_) {}
      }
      await FlutterBluePlus.adapterState
          .where((s) => s == BluetoothAdapterState.on)
          .first
          .timeout(const Duration(seconds: 6), onTimeout: () => BluetoothAdapterState.off);
      if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) {
        setState(() => _error = 'Bluetooth kapalı');
        return;
      }
    }
    _scanSub?.cancel();
    _scanSub = FlutterBluePlus.scanResults.listen((r) {
      if (!mounted) return;
      final list = r.where((e) => e.device.platformName.isNotEmpty || e.advertisementData.advName.isNotEmpty).toList()
        ..sort((a, b) => b.rssi.compareTo(a.rssi));
      setState(() => _scan = list);
    });
    setState(() => _scanning = true);
    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
      await FlutterBluePlus.isScanning.where((s) => !s).first;
    } catch (e) {
      _error = 'Tarama hatası: $e';
    }
    if (mounted) setState(() => _scanning = false);
  }

  bool _looksLikeRobot(ScanResult r) {
    final uuids = r.advertisementData.serviceUuids;
    return uuids.contains(BleTransport.nusService) || uuids.contains(BleTransport.hm10Service);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Robota bağlan')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SegmentedButton<LinkKind>(
          segments: const [
            ButtonSegment(value: LinkKind.websocket, label: Text('Wi-Fi'), icon: Icon(Icons.wifi)),
            ButtonSegment(value: LinkKind.ble, label: Text('BLE'), icon: Icon(Icons.bluetooth)),
            ButtonSegment(value: LinkKind.simulator, label: Text('Simülatör'), icon: Icon(Icons.smart_toy)),
          ],
          selected: {_kind == LinkKind.tcp ? LinkKind.websocket : _kind},
          onSelectionChanged: (s) => setState(() => _kind = s.first),
        ),
        const SizedBox(height: 20),
        if (_kind == LinkKind.websocket || _kind == LinkKind.tcp) ...[
          Text('Telefon ile robot aynı Wi-Fi ağında olmalıdır (ör. robotun açtığı erişim noktası).',
              style: t.textTheme.bodyMedium),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              flex: 3,
              child: TextField(
                controller: _host,
                decoration: const InputDecoration(labelText: 'Robot IP adresi', border: OutlineInputBorder()),
                keyboardType: TextInputType.url,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _port,
                decoration: const InputDecoration(labelText: 'Port', border: OutlineInputBorder()),
                keyboardType: TextInputType.number,
              ),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            const Text('Protokol:'),
            const SizedBox(width: 12),
            ChoiceChip(
              label: const Text('WebSocket'),
              selected: _kind == LinkKind.websocket,
              onSelected: (_) => setState(() => _kind = LinkKind.websocket),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('TCP'),
              selected: _kind == LinkKind.tcp,
              onSelected: (_) => setState(() => _kind = LinkKind.tcp),
            ),
          ]),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.link),
            label: const Text('Bağlan'),
            onPressed: _busy
                ? null
                : () => _connect(LinkConfig(
                      kind: _kind,
                      host: _host.text.trim(),
                      port: int.tryParse(_port.text.trim()) ?? 81,
                    )),
          ),
        ],
        if (_kind == LinkKind.ble) ...[
          Text('Robot, Nordic UART (ESP32/nRF) veya HM-10 (FFE0/FFE1) servisini yayınlamalıdır.',
              style: t.textTheme.bodyMedium),
          const SizedBox(height: 12),
          FilledButton.icon(
            icon: _scanning
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.bluetooth_searching),
            label: Text(_scanning ? 'Taranıyor…' : 'Cihazları tara'),
            onPressed: _scanning || _busy ? null : _startScan,
          ),
          const SizedBox(height: 8),
          for (final r in _scan)
            Card(
              child: ListTile(
                leading: Icon(Icons.bluetooth, color: _looksLikeRobot(r) ? t.colorScheme.primary : null),
                title: Text(r.device.platformName.isNotEmpty ? r.device.platformName : r.advertisementData.advName),
                subtitle: Text('${r.device.remoteId.str} · ${r.rssi} dBm${_looksLikeRobot(r) ? ' · UART' : ''}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy
                    ? null
                    : () => _connect(LinkConfig(
                          kind: LinkKind.ble,
                          bleId: r.device.remoteId.str,
                          bleName: r.device.platformName.isNotEmpty ? r.device.platformName : r.advertisementData.advName,
                        )),
              ),
            ),
        ],
        if (_kind == LinkKind.simulator) ...[
          Text(
            'Donanım olmadan uygulamayı denemek için yerleşik robot simülatörü. Manuel komutlara yanıt verir, '
            'istasyona kendisi yerleşir; pil, şarj, eğim, mesafe, IR ve kutu bilgisi üretir.',
            style: t.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.smart_toy),
            label: const Text('Simülatörü başlat'),
            onPressed: _busy ? null : () => _connect(const LinkConfig(kind: LinkKind.simulator)),
          ),
        ],
        if (_busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(_error!, style: TextStyle(color: t.colorScheme.error)),
          ),
      ]),
    );
  }
}
