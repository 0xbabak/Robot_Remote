import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Detection parameters. Pass/fail limits that come from the specification
/// (30 s, 0.8-1.2 m, 5 s, 2 s) are fixed in the evaluator and are not editable here.
class AppSettings {
  const AppSettings({
    this.fallAngleDeg = 45,
    this.recoverAngleDeg = 8,
    this.dockDistanceCm = 10,
    this.moveSpeedCmps = 3,
    this.turnRateDps = 20,
    this.sensorFacesFront = true,
    this.maxDistanceJumpCm = 40,
  });

  /// |tilt| at or above this angle means the robot has fallen.
  final double fallAngleDeg;

  /// |tilt| at or above this angle (below fall) means the robot is recovering its balance.
  final double recoverAngleDeg;

  /// Distance sensor reading at or below which the robot is at the station.
  final double dockDistanceCm;

  /// Rate of change of the distance reading above which the robot is moving.
  final double moveSpeedCmps;

  /// Yaw rate above which the robot is turning.
  final double turnRateDps;

  /// True if the distance sensor looks forward (distance falls when driving forward).
  final bool sensorFacesFront;

  /// A larger change between two readings is treated as a sensor glitch / new target.
  final double maxDistanceJumpCm;

  AppSettings copyWith({
    double? fallAngleDeg,
    double? recoverAngleDeg,
    double? dockDistanceCm,
    double? moveSpeedCmps,
    double? turnRateDps,
    bool? sensorFacesFront,
    double? maxDistanceJumpCm,
  }) =>
      AppSettings(
        fallAngleDeg: fallAngleDeg ?? this.fallAngleDeg,
        recoverAngleDeg: recoverAngleDeg ?? this.recoverAngleDeg,
        dockDistanceCm: dockDistanceCm ?? this.dockDistanceCm,
        moveSpeedCmps: moveSpeedCmps ?? this.moveSpeedCmps,
        turnRateDps: turnRateDps ?? this.turnRateDps,
        sensorFacesFront: sensorFacesFront ?? this.sensorFacesFront,
        maxDistanceJumpCm: maxDistanceJumpCm ?? this.maxDistanceJumpCm,
      );

  Map<String, dynamic> toJson() => {
        'fallAngleDeg': fallAngleDeg,
        'recoverAngleDeg': recoverAngleDeg,
        'dockDistanceCm': dockDistanceCm,
        'moveSpeedCmps': moveSpeedCmps,
        'turnRateDps': turnRateDps,
        'sensorFacesFront': sensorFacesFront,
        'maxDistanceJumpCm': maxDistanceJumpCm,
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) {
    const d = AppSettings();
    double n(String k, double def) => (j[k] as num?)?.toDouble() ?? def;
    return AppSettings(
      fallAngleDeg: n('fallAngleDeg', d.fallAngleDeg),
      recoverAngleDeg: n('recoverAngleDeg', d.recoverAngleDeg),
      dockDistanceCm: n('dockDistanceCm', d.dockDistanceCm),
      moveSpeedCmps: n('moveSpeedCmps', d.moveSpeedCmps),
      turnRateDps: n('turnRateDps', d.turnRateDps),
      sensorFacesFront: j['sensorFacesFront'] as bool? ?? d.sensorFacesFront,
      maxDistanceJumpCm: n('maxDistanceJumpCm', d.maxDistanceJumpCm),
    );
  }
}

class SettingsStore extends ChangeNotifier {
  SettingsStore(this._prefs) {
    final raw = _prefs.getString(_key);
    if (raw != null) {
      try {
        _value = AppSettings.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
      } catch (_) {}
    }
  }

  static const _key = 'settings.v2';
  final SharedPreferences _prefs;
  AppSettings _value = const AppSettings();

  AppSettings get value => _value;

  Future<void> update(AppSettings s) async {
    _value = s;
    notifyListeners();
    await _prefs.setString(_key, jsonEncode(s.toJson()));
  }
}
