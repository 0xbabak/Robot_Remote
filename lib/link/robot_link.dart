import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../analysis/motion.dart';
import '../models/settings.dart';
import '../models/telemetry.dart';
import 'transport.dart';

enum LinkState { disconnected, connecting, connected, reconnecting }

extension LinkStateText on LinkState {
  String get label => switch (this) {
        LinkState.disconnected => 'Bağlı değil',
        LinkState.connecting => 'Bağlanıyor…',
        LinkState.connected => 'Bağlı',
        LinkState.reconnecting => 'Yeniden bağlanıyor…',
      };
}

/// Owns the wireless connection to the robot.
///
/// * Sends `{"t":"ping","seq":n}` every second; the robot answers with telemetry,
///   so status is refreshed at 1 Hz as required.
/// * Measures the time between received messages; the longest gap since
///   [resetGapMonitor] is reported (the spec allows at most 2 s).
/// * Reconnects automatically if the link drops.
class RobotLink extends ChangeNotifier {
  RobotLink(this._prefs) {
    final raw = _prefs.getString(_key);
    if (raw != null) {
      try {
        config = LinkConfig.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
      } catch (_) {}
    }
  }

  static const _key = 'link.v1';
  static const historyLength = 120;
  final SharedPreferences _prefs;

  LinkConfig? config;

  /// Detection settings used for the live motion estimate.
  AppSettings settings = const AppSettings();
  MotionAnalyzer? _analyzer;
  final _clock = Stopwatch()..start();

  /// Live motion estimate from the robot's sensors (distance, yaw, tilt).
  MotionSnapshot motion = const MotionSnapshot();
  LinkState state = LinkState.disconnected;
  String? lastError;

  RobotTransport? _t;
  StreamSubscription<String>? _sub;
  Timer? _pingTimer, _reconnectTimer, _uiTimer;
  bool _wanted = false;

  Telemetry? latest;
  final List<Telemetry> history = [];
  final _telCtrl = StreamController<Telemetry>.broadcast();
  Stream<Telemetry> get telemetryStream => _telCtrl.stream;

  int _seq = 0;
  final Map<int, DateTime> _pingSent = {};
  double? latencyMs;
  DateTime? lastRxAt;
  final List<DateTime> _rxTimes = [];

  DateTime _gapRef = DateTime.now();
  double maxGapS = 0;
  int dropouts = 0;

  bool get isConnected => state == LinkState.connected;
  SimulatedRobot? get simulator => _t is SimulatedRobot ? _t as SimulatedRobot : null;

  /// Seconds since the last message (or since the gap monitor was reset).
  double get currentGapS {
    final ref = (lastRxAt != null && lastRxAt!.isAfter(_gapRef)) ? lastRxAt! : _gapRef;
    return DateTime.now().difference(ref).inMilliseconds / 1000;
  }

  /// Messages per second over the last 5 s.
  double get rateHz {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 5));
    return _rxTimes.where((t) => t.isAfter(cutoff)).length / 5;
  }

  /// True when the latest telemetry is no older than 2.5 s.
  bool get telemetryFresh => latest != null && DateTime.now().difference(latest!.receivedAt).inMilliseconds <= 2500;

  void resetGapMonitor() {
    _gapRef = DateTime.now();
    maxGapS = 0;
    dropouts = 0;
  }

  Future<void> connect(LinkConfig c) async {
    await disconnect();
    config = c;
    await _prefs.setString(_key, jsonEncode(c.toJson()));
    _wanted = true;
    lastError = null;
    _uiTimer ??= Timer.periodic(const Duration(milliseconds: 500), (_) => notifyListeners());
    await _open(first: true);
  }

  Future<void> _open({bool first = false}) async {
    final c = config;
    if (c == null || !_wanted) return;
    state = first ? LinkState.connecting : LinkState.reconnecting;
    notifyListeners();
    final t = RobotTransport.create(c);
    try {
      await t.open();
    } catch (e) {
      lastError = _friendly(e);
      try {
        await t.close();
      } catch (_) {}
      if (first) {
        _wanted = false;
        state = LinkState.disconnected;
        notifyListeners();
      } else {
        _scheduleReconnect();
      }
      return;
    }
    if (!_wanted) {
      await t.close();
      return;
    }
    _t = t;
    lastError = null;
    _sub = t.messages.listen(_onLine, onDone: _onLost);
    state = LinkState.connected;
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 1), (_) => _ping());
    _ping();
    notifyListeners();
  }

  void _ping() {
    final seq = ++_seq;
    _pingSent[seq] = DateTime.now();
    _pingSent.removeWhere((k, _) => k < seq - 10);
    send({'t': 'ping', 'seq': seq});
  }

  void _onLost() {
    _pingTimer?.cancel();
    _sub = null;
    _t = null;
    if (_wanted) {
      lastError = 'Bağlantı koptu';
      _scheduleReconnect();
    } else {
      state = LinkState.disconnected;
    }
    notifyListeners();
  }

  void _scheduleReconnect() {
    state = LinkState.reconnecting;
    notifyListeners();
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(milliseconds: 800), () => _open());
  }

  void _onLine(String line) {
    final now = DateTime.now();
    final tel = Telemetry.tryParse(line, now);
    if (tel == null) return;
    final ref = (lastRxAt != null && lastRxAt!.isAfter(_gapRef)) ? lastRxAt! : _gapRef;
    final gap = now.difference(ref).inMilliseconds / 1000;
    if (gap > maxGapS) maxGapS = gap;
    if (gap > 2.0) dropouts++;
    lastRxAt = now;
    _rxTimes.add(now);
    _rxTimes.removeWhere((t) => now.difference(t).inSeconds > 6);
    if (tel.seq != null && _pingSent.containsKey(tel.seq)) {
      latencyMs = now.difference(_pingSent.remove(tel.seq)!).inMicroseconds / 1000;
    }
    latest = tel;
    _analyzer ??= MotionAnalyzer(settings);
    motion = _analyzer!.update(_clock.elapsedMicroseconds / 1e6, tel);
    history.add(tel);
    if (history.length > historyLength) history.removeAt(0);
    _telCtrl.add(tel);
    notifyListeners();
  }

  /// Drive command: fwd, back, left, right, stop or dock.
  Future<void> command(String c) => send({'t': 'cmd', 'c': c});

  void applySettings(AppSettings s) {
    settings = s;
    _analyzer = null;
  }

  Future<void> send(Map<String, dynamic> msg) async {
    try {
      await _t?.send(jsonEncode(msg));
    } catch (_) {}
  }

  Future<void> disconnect() async {
    _wanted = false;
    _pingTimer?.cancel();
    _reconnectTimer?.cancel();
    await _sub?.cancel();
    _sub = null;
    final t = _t;
    _t = null;
    if (t != null) {
      try {
        await t.close();
      } catch (_) {}
    }
    state = LinkState.disconnected;
    notifyListeners();
  }

  static String _friendly(Object e) {
    final s = e.toString();
    if (s.contains('TimeoutException')) return 'Zaman aşımı: robot yanıt vermedi';
    if (s.contains('SocketException')) return 'Ağ hatası: robotun IP/port bilgisini ve Wi-Fi ağını kontrol edin';
    return s.replaceFirst('Bad state: ', '');
  }

  @override
  void dispose() {
    _uiTimer?.cancel();
    disconnect();
    _telCtrl.close();
    super.dispose();
  }
}
