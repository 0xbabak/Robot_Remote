import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Detection parameters. Pass/fail limits that come from the specification
/// (30 s, 0.8-1.2 m, 5 s, 2 s) are fixed in the evaluator and are not editable here.
class AppSettings {
  const AppSettings({
    this.fallAngleDeg = 36,
    this.recoverAngleDeg = 8,
    this.stationRadiusM = 0.06,
    this.moveSpeedMps = 0.06,
    this.turnRateDps = 25,
    this.recordVideo = true,
    this.highResolution = false,
  });

  /// |tilt| at or above this angle means the robot has fallen (robot E-Stop: 36°).
  final double fallAngleDeg;

  /// |tilt| at or above this angle (below fall) means the robot is recovering its balance.
  final double recoverAngleDeg;

  /// How far (along the floor) the robot may be from the saved charging position.
  final double stationRadiusM;

  /// Speed (camera) above which the robot is moving.
  final double moveSpeedMps;

  /// Yaw rate (camera) above which the robot is turning.
  final double turnRateDps;

  final bool recordVideo;
  final bool highResolution;

  AppSettings copyWith({
    double? fallAngleDeg,
    double? recoverAngleDeg,
    double? stationRadiusM,
    double? moveSpeedMps,
    double? turnRateDps,
    bool? recordVideo,
    bool? highResolution,
  }) =>
      AppSettings(
        fallAngleDeg: fallAngleDeg ?? this.fallAngleDeg,
        recoverAngleDeg: recoverAngleDeg ?? this.recoverAngleDeg,
        stationRadiusM: stationRadiusM ?? this.stationRadiusM,
        moveSpeedMps: moveSpeedMps ?? this.moveSpeedMps,
        turnRateDps: turnRateDps ?? this.turnRateDps,
        recordVideo: recordVideo ?? this.recordVideo,
        highResolution: highResolution ?? this.highResolution,
      );

  Map<String, dynamic> toJson() => {
        'fallAngleDeg': fallAngleDeg,
        'recoverAngleDeg': recoverAngleDeg,
        'stationRadiusM': stationRadiusM,
        'moveSpeedMps': moveSpeedMps,
        'turnRateDps': turnRateDps,
        'recordVideo': recordVideo,
        'highResolution': highResolution,
      };

  factory AppSettings.fromJson(Map<String, dynamic> j) {
    const d = AppSettings();
    double n(String k, double def) => (j[k] as num?)?.toDouble() ?? def;
    return AppSettings(
      fallAngleDeg: n('fallAngleDeg', d.fallAngleDeg),
      recoverAngleDeg: n('recoverAngleDeg', d.recoverAngleDeg),
      stationRadiusM: n('stationRadiusM', d.stationRadiusM),
      moveSpeedMps: n('moveSpeedMps', d.moveSpeedMps),
      turnRateDps: n('turnRateDps', d.turnRateDps),
      recordVideo: j['recordVideo'] as bool? ?? d.recordVideo,
      highResolution: j['highResolution'] as bool? ?? d.highResolution,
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

  static const _key = 'settings.v4';
  final SharedPreferences _prefs;
  AppSettings _value = const AppSettings();

  AppSettings get value => _value;

  Future<void> update(AppSettings s) async {
    _value = s;
    notifyListeners();
    await _prefs.setString(_key, jsonEncode(s.toJson()));
  }
}
