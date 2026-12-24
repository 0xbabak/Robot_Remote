import 'dart:convert';
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../vision/qr_geometry.dart';

/// Camera setup for the side view with two QR codes (robot side + charging station side).
class Calibration {
  const Calibration({
    this.qrSizeM = 0.045,
    this.forwardIsRight = true,
    this.stationCenter,
    this.dockOffsetM,
    this.tiltOffsetDeg = 0,
    this.flip180 = false,
  });

  /// Printed edge length of both QR codes (black squares only), metres.
  final double qrSizeM;

  /// True when the robot's front points to the right of the picture.
  final bool forwardIsRight;

  /// Station code centre in the upright frame, normalised 0-1 (remembered so that
  /// the position origin stays fixed even when the station code is briefly hidden).
  final Offset? stationCenter;

  /// Robot position (metres from the station code) when it sits correctly on the charger.
  final double? dockOffsetM;

  /// Tilt read while the robot stands upright; subtracted from every reading.
  final double tiltOffsetDeg;

  final bool flip180;

  bool get hasStation => stationCenter != null;
  bool get hasDock => dockOffsetM != null;

  /// The docking point on the floor axis used by the evaluator.
  Offset? get stationFloor => dockOffsetM == null ? null : Offset(dockOffsetM!, 0);

  SideView get sideView => SideView(qrSizeM: qrSizeM, forwardIsRight: forwardIsRight, tiltOffsetDeg: tiltOffsetDeg);

  Calibration copyWith({
    double? qrSizeM,
    bool? forwardIsRight,
    Offset? stationCenter,
    double? dockOffsetM,
    bool clearDock = false,
    double? tiltOffsetDeg,
    bool? flip180,
  }) =>
      Calibration(
        qrSizeM: qrSizeM ?? this.qrSizeM,
        forwardIsRight: forwardIsRight ?? this.forwardIsRight,
        stationCenter: stationCenter ?? this.stationCenter,
        dockOffsetM: clearDock ? null : (dockOffsetM ?? this.dockOffsetM),
        tiltOffsetDeg: tiltOffsetDeg ?? this.tiltOffsetDeg,
        flip180: flip180 ?? this.flip180,
      );

  Map<String, dynamic> toJson() => {
        'qrSizeM': qrSizeM,
        'forwardIsRight': forwardIsRight,
        if (stationCenter != null) 'stationCenter': [stationCenter!.dx, stationCenter!.dy],
        if (dockOffsetM != null) 'dockOffsetM': dockOffsetM,
        'tiltOffsetDeg': tiltOffsetDeg,
        'flip180': flip180,
        'robotCode': QrCodes.robot,
        'stationCode': QrCodes.station,
      };

  factory Calibration.fromJson(Map<String, dynamic> j) {
    final sc = j['stationCenter'] as List?;
    return Calibration(
      qrSizeM: (j['qrSizeM'] as num?)?.toDouble() ?? 0.045,
      forwardIsRight: j['forwardIsRight'] as bool? ?? true,
      stationCenter: sc == null ? null : Offset((sc[0] as num).toDouble(), (sc[1] as num).toDouble()),
      dockOffsetM: (j['dockOffsetM'] as num?)?.toDouble(),
      tiltOffsetDeg: (j['tiltOffsetDeg'] as num?)?.toDouble() ?? 0,
      flip180: j['flip180'] as bool? ?? false,
    );
  }
}

class CalibrationStore extends ChangeNotifier {
  CalibrationStore(this._prefs) {
    final raw = _prefs.getString(_key);
    if (raw != null) {
      try {
        _value = Calibration.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
      } catch (_) {}
    }
  }

  static const _key = 'qrsetup.v1';
  final SharedPreferences _prefs;
  Calibration _value = const Calibration();

  Calibration get value => _value;

  Future<void> save(Calibration c) async {
    _value = c;
    notifyListeners();
    await _prefs.setString(_key, jsonEncode(c.toJson()));
  }
}
