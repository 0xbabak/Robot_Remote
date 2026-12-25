import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

enum LinkKind { websocket, tcp, ble, simulator }

extension LinkKindText on LinkKind {
  String get label => switch (this) {
        LinkKind.websocket => 'Wi-Fi (WebSocket)',
        LinkKind.tcp => 'Wi-Fi (TCP)',
        LinkKind.ble => 'Bluetooth LE',
        LinkKind.simulator => 'Simülatör',
      };
}

class LinkConfig {
  const LinkConfig({required this.kind, this.host = '192.168.4.1', this.port = 81, this.bleId, this.bleName});
  final LinkKind kind;
  final String host;
  final int port;
  final String? bleId;
  final String? bleName;

  String get summary => switch (kind) {
        LinkKind.websocket => 'ws://$host:$port',
        LinkKind.tcp => 'tcp://$host:$port',
        LinkKind.ble => bleName?.isNotEmpty == true ? bleName! : (bleId ?? 'BLE'),
        LinkKind.simulator => 'Simüle robot',
      };

  Map<String, dynamic> toJson() => {'kind': kind.name, 'host': host, 'port': port, 'bleId': bleId, 'bleName': bleName};

  factory LinkConfig.fromJson(Map<String, dynamic> j) => LinkConfig(
        kind: LinkKind.values.byName(j['kind'] as String),
        host: j['host'] as String? ?? '192.168.4.1',
        port: j['port'] as int? ?? 81,
        bleId: j['bleId'] as String?,
        bleName: j['bleName'] as String?,
      );
}

/// A bidirectional, line-oriented text channel to the robot.
/// [messages] completes (onDone) when the connection is lost.
abstract class RobotTransport {
  Stream<String> get messages;
  Future<void> open();
  Future<void> send(String line);
  Future<void> close();

  static RobotTransport create(LinkConfig c) => switch (c.kind) {
        LinkKind.websocket => WebSocketTransport(c.host, c.port),
        LinkKind.tcp => TcpTransport(c.host, c.port),
        LinkKind.ble => BleTransport(c.bleId!),
        LinkKind.simulator => SimulatedRobot(),
      };
}

/// Splits arbitrary text chunks into complete lines (also accepts one JSON object per chunk).
class LineAssembler {
  final _buf = StringBuffer();

  Iterable<String> add(String chunk) sync* {
    _buf.write(chunk);
    var s = _buf.toString();
    _buf.clear();
    var idx = s.indexOf('\n');
    while (idx >= 0) {
      final line = s.substring(0, idx).trim();
      if (line.isNotEmpty) yield line;
      s = s.substring(idx + 1);
      idx = s.indexOf('\n');
    }
    final rest = s.trim();
    // A complete JSON object without a trailing newline (typical for WebSocket frames).
    if (rest.startsWith('{') && rest.endsWith('}')) {
      yield rest;
    } else if (rest.length > 4096) {
      // Garbage guard.
    } else {
      _buf.write(s);
    }
  }
}

class WebSocketTransport implements RobotTransport {
  WebSocketTransport(this.host, this.port);
  final String host;
  final int port;
  WebSocket? _ws;
  final _ctrl = StreamController<String>.broadcast();
  final _asm = LineAssembler();

  @override
  Stream<String> get messages => _ctrl.stream;

  @override
  Future<void> open() async {
    final ws = await WebSocket.connect('ws://$host:$port/').timeout(const Duration(seconds: 5));
    ws.pingInterval = const Duration(seconds: 1);
    _ws = ws;
    ws.listen(
      (data) {
        final text = data is String ? data : utf8.decode(data as List<int>, allowMalformed: true);
        for (final l in _asm.add(text)) {
          _ctrl.add(l);
        }
      },
      onDone: () => _ctrl.close(),
      onError: (_) => _ctrl.close(),
      cancelOnError: true,
    );
  }

  @override
  Future<void> send(String line) async => _ws?.add(line);

  @override
  Future<void> close() async {
    await _ws?.close();
    if (!_ctrl.isClosed) await _ctrl.close();
  }
}

class TcpTransport implements RobotTransport {
  TcpTransport(this.host, this.port);
  final String host;
  final int port;
  Socket? _s;
  final _ctrl = StreamController<String>.broadcast();
  final _asm = LineAssembler();

  @override
  Stream<String> get messages => _ctrl.stream;

  @override
  Future<void> open() async {
    final s = await Socket.connect(host, port, timeout: const Duration(seconds: 5));
    s.setOption(SocketOption.tcpNoDelay, true);
    _s = s;
    s.listen(
      (data) {
        for (final l in _asm.add(utf8.decode(data, allowMalformed: true))) {
          _ctrl.add(l);
        }
      },
      onDone: () => _ctrl.close(),
      onError: (_) => _ctrl.close(),
      cancelOnError: true,
    );
  }

  @override
  Future<void> send(String line) async => _s?.write('$line\n');

  @override
  Future<void> close() async {
    _s?.destroy();
    if (!_ctrl.isClosed) await _ctrl.close();
  }
}

/// BLE serial link. Supports the Nordic UART Service (ESP32, nRF) and
/// HM-10 style modules (service FFE0 / characteristic FFE1).
class BleTransport implements RobotTransport {
  BleTransport(this.remoteId);
  final String remoteId;

  static final nusService = Guid('6E400001-B5A3-F393-E0A9-E50E24DCCA9E');
  static final nusRx = Guid('6E400002-B5A3-F393-E0A9-E50E24DCCA9E'); // app -> robot
  static final nusTx = Guid('6E400003-B5A3-F393-E0A9-E50E24DCCA9E'); // robot -> app
  static final hm10Service = Guid('FFE0');
  static final hm10Char = Guid('FFE1');

  BluetoothDevice? _dev;
  BluetoothCharacteristic? _write;
  final _ctrl = StreamController<String>.broadcast();
  final _asm = LineAssembler();
  final _subs = <StreamSubscription>[];
  int _mtu = 23;

  @override
  Stream<String> get messages => _ctrl.stream;

  @override
  Future<void> open() async {
    final dev = BluetoothDevice.fromId(remoteId);
    _dev = dev;
    await dev.connect(license: License.nonprofit, timeout: const Duration(seconds: 10));
    _mtu = dev.mtuNow;
    final services = await dev.discoverServices();
    BluetoothCharacteristic? notify, write;
    for (final s in services) {
      if (s.uuid == nusService) {
        for (final c in s.characteristics) {
          if (c.uuid == nusTx) notify = c;
          if (c.uuid == nusRx) write = c;
        }
      } else if (s.uuid == hm10Service && notify == null) {
        for (final c in s.characteristics) {
          if (c.uuid == hm10Char) notify = write = c;
        }
      }
    }
    if (notify == null) {
      await dev.disconnect();
      throw StateError('Robotta UART servisi bulunamadı (NUS veya FFE0/FFE1)');
    }
    _write = write;
    _subs.add(notify.onValueReceived.listen((bytes) {
      for (final l in _asm.add(utf8.decode(bytes, allowMalformed: true))) {
        _ctrl.add(l);
      }
    }));
    _subs.add(dev.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected && !_ctrl.isClosed) _ctrl.close();
    }));
    await notify.setNotifyValue(true);
  }

  @override
  Future<void> send(String line) async {
    final w = _write;
    if (w == null) return;
    final bytes = utf8.encode('$line\n');
    final chunk = math.max(20, _mtu - 3);
    final noResp = w.properties.writeWithoutResponse;
    for (var i = 0; i < bytes.length; i += chunk) {
      await w.write(bytes.sublist(i, math.min(bytes.length, i + chunk)), withoutResponse: noResp);
    }
  }

  @override
  Future<void> close() async {
    for (final s in _subs) {
      await s.cancel();
    }
    await _dev?.disconnect();
    if (!_ctrl.isClosed) await _ctrl.close();
  }
}

/// In-app robot for demonstrations and development without hardware.
///
/// A small physics model: the robot drives on a line in front of a wall that holds
/// the charging station. The distance sensor reads the wall, the 38 kHz IR receiver
/// sees the station beacon when facing it. It obeys the same commands as the real
/// robot (fwd/back/left/right), stops by itself when commands stop arriving, docks by
/// itself once it is left idle inside the station's 30 cm approach zone, and pushes
/// telemetry at 5 Hz plus on every ping.
class SimulatedRobot implements RobotTransport {
  final _ctrl = StreamController<String>.broadcast();
  final _rnd = math.Random();
  final _sw = Stopwatch();
  Timer? _physics, _push;

  double battery = 76;
  bool charging = false;
  double distToWall = 180; // cm, along the robot axis when yaw = 0
  double yaw = 0; // deg
  double _v = 0, _w = 0; // cm/s, deg/s
  String command = 'idle';
  bool docking = false;
  DateTime _lastCmd = DateTime.now();
  double? _dockedAt;
  double _kick = 0, _kickT = 0, _lastT = 0;

  @override
  Stream<String> get messages => _ctrl.stream;

  @override
  Future<void> open() async {
    _sw.start();
    _physics = Timer.periodic(const Duration(milliseconds: 50), (_) => _step());
    _push = Timer.periodic(const Duration(milliseconds: 200), (_) => _emit(null));
  }

  double get _t => _sw.elapsedMilliseconds / 1000;

  void _step() {
    final t = _t, dt = t - _lastT;
    _lastT = t;
    final manual = !docking && command != 'idle';
    if (manual && DateTime.now().difference(_lastCmd).inMilliseconds > 600) command = 'idle'; // safety watchdog
    // Autonomous docking: idle inside the approach zone and not on the charger yet.
    if (!docking && command == 'idle' && !charging && distToWall <= 30 && distToWall > 6) docking = true;
    var v = 0.0, w = 0.0;
    if (docking) {
      final err = _wrap(-yaw);
      if (err.abs() > 3) {
        w = err.sign * 40;
        command = err > 0 ? 'left' : 'right';
      } else if (distToWall > 6) {
        v = distToWall > 25 ? 18 : 8;
        command = 'fwd';
      } else {
        docking = false;
        command = 'idle';
        _dockedAt = t;
      }
    } else {
      switch (command) {
        case 'fwd':
          v = 20;
        case 'back':
          v = -20;
        case 'left':
          w = 45;
        case 'right':
          w = -45;
      }
    }
    _v += (v - _v) * math.min(1, dt * 6);
    _w += (w - _w) * math.min(1, dt * 8);
    yaw = _wrap(yaw + _w * dt);
    distToWall = (distToWall - _v * math.cos(yaw * math.pi / 180) * dt).clamp(4.0, 400.0);
    if (_dockedAt != null && !charging && t - _dockedAt! > 1.5 && distToWall <= 8) charging = true;
    if (distToWall > 9 && charging) {
      charging = false;
      _dockedAt = null;
    }
    battery = (battery + (charging ? 0.02 : -0.002) * dt * 20).clamp(0, 100);
  }

  static double _wrap(double a) => (a + 540) % 360 - 180;

  double get tilt {
    final dt = _t - _kickT;
    final kick = _kick * math.exp(-dt / 1.2) * math.cos(dt * 4);
    return 0.6 * math.sin(_t * 1.7) + (_rnd.nextDouble() - 0.5) * 0.6 + _v * 0.12 + kick;
  }

  double get distanceReading {
    if (yaw.abs() < 35) return distToWall / math.cos(yaw * math.pi / 180) + (_rnd.nextDouble() - 0.5) * 0.8;
    return 160 + (_rnd.nextDouble() - 0.5) * 0.8; // side wall
  }

  int get irReading {
    if (distToWall > 220) return 0;
    if (yaw.abs() < 12) return 2;
    if (yaw.abs() < 45) return yaw > 0 ? 4 : 1; // beacon appears on the opposite side
    return 0;
  }

  void push() {
    _kick = 18;
    _kickT = _t;
  }

  void _emit(int? seq) {
    if (_ctrl.isClosed) return;
    _ctrl.add(jsonEncode({
      't': 'tel',
      'bat': double.parse(battery.toStringAsFixed(1)),
      'v': double.parse((6.6 + battery / 100 * 1.8).toStringAsFixed(2)),
      'chg': charging ? 1 : 0,
      'tilt': double.parse(tilt.toStringAsFixed(2)),
      'dist': double.parse(distanceReading.toStringAsFixed(1)),
      'ir': irReading,
      'yaw': double.parse(yaw.toStringAsFixed(1)),
      'mot': command,
      'dock': distToWall <= 8 ? 1 : 0,
      'seq': ?seq,
      'ms': _sw.elapsedMilliseconds,
    }));
  }

  @override
  Future<void> send(String line) async {
    try {
      final m = jsonDecode(line) as Map;
      if (m['t'] == 'ping') {
        Future.delayed(Duration(milliseconds: 15 + _rnd.nextInt(30)), () => _emit(m['seq'] as int?));
      } else if (m['t'] == 'cmd') {
        final c = m['c'] as String;
        if (const ['fwd', 'back', 'left', 'right'].contains(c)) {
          docking = false;
          command = c;
          _lastCmd = DateTime.now();
        }
      }
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    _physics?.cancel();
    _push?.cancel();
    _sw.stop();
    if (!_ctrl.isClosed) await _ctrl.close();
  }
}
