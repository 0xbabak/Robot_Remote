import 'dart:io';
import 'dart:ui' show Offset, Size;

import 'package:camera/camera.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';

import 'qr_geometry.dart';

/// Finds our two QR codes in camera frames with Google ML Kit (on-device).
class QrTracker {
  final _scanner = BarcodeScanner(formats: [BarcodeFormat.qrCode]);

  /// Other QR codes seen in the last frame (shown so a wrong code is easy to spot).
  int foreignCodes = 0;

  /// Scans one frame. [rotationDeg] turns the raw sensor image upright (0, 90, 180, 270).
  Future<Map<QrRole, QrSighting>> scan(CameraImage img, int rotationDeg) async {
    final input = _toInputImage(img, rotationDeg);
    if (input == null) return const {};
    final codes = await _scanner.processImage(input);
    final upright = rotationDeg % 180 == 0
        ? Size(img.width.toDouble(), img.height.toDouble())
        : Size(img.height.toDouble(), img.width.toDouble());
    final out = <QrRole, QrSighting>{};
    var foreign = 0;
    for (final c in codes) {
      final role = roleOfPayload(c.rawValue);
      if (role == null) {
        foreign++;
        continue;
      }
      if (c.cornerPoints.length != 4) continue;
      out[role] = QrSighting(
        role,
        [for (final p in c.cornerPoints) Offset(p.x.toDouble(), p.y.toDouble())],
        upright,
      );
    }
    foreignCodes = foreign;
    return out;
  }

  InputImage? _toInputImage(CameraImage img, int rotationDeg) {
    if (img.planes.isEmpty) return null;
    final format = InputImageFormatValue.fromRawValue(img.format.raw as int);
    if (Platform.isAndroid && format != InputImageFormat.nv21) return null;
    if (Platform.isIOS && format != InputImageFormat.bgra8888) return null;
    final rotation = InputImageRotationValue.fromRawValue(rotationDeg) ?? InputImageRotation.rotation0deg;
    return InputImage.fromBytes(
      bytes: img.planes.first.bytes,
      metadata: InputImageMetadata(
        size: Size(img.width.toDouble(), img.height.toDouble()),
        rotation: rotation,
        format: format!,
        bytesPerRow: img.planes.first.bytesPerRow,
      ),
    );
  }

  Future<void> close() => _scanner.close();
}
