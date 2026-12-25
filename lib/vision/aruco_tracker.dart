import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Offset, Size;

import 'package:camera/camera.dart';
import 'package:opencv_dart/opencv.dart' as cv;

import 'marker_geometry.dart';

/// Turns a point of the raw sensor image (size [w]×[h]) into the upright frame, given the
/// clockwise rotation that makes the image upright.
Offset uprightPoint(double x, double y, int rotationDeg, int w, int h) => switch (rotationDeg % 360) {
      90 => Offset(h - y, x),
      180 => Offset(w - x, h - y),
      270 => Offset(y, w - x),
      _ => Offset(x, y),
    };

/// Finds our three ArUco markers (5x5_1000: robot 917, station 918, medicine box 919) in
/// camera frames with OpenCV.
/// Detection runs on the grey image of the raw sensor frame (no rotation copy); corner
/// points are turned upright afterwards.
class ArucoTracker {
  ArucoTracker() {
    final params = cv.ArucoDetectorParameters.empty()
      ..cornerRefinementMethod = 1 // CORNER_REFINE_SUBPIX: steadier corners → steadier pose
      ..minMarkerPerimeterRate = 0.01; // allow small markers (≈ 5 px side per 1000 px)
    _detector = cv.ArucoDetector.create(
      cv.ArucoDictionary.predefined(cv.PredefinedDictionaryType.DICT_5X5_1000),
      params,
    );
  }

  late final cv.ArucoDetector _detector;
  cv.Mat? _gray;

  /// Other ArUco markers seen in the last frame (shown so a wrong marker is easy to spot).
  int foreignMarkers = 0;

  Future<Map<MarkerRole, MarkerSighting>> scan(CameraImage img, int rotationDeg) async {
    final gray = _toGray(img);
    if (gray == null) return const {};
    final (corners, ids, rejected) = await _detector.detectMarkersAsync(gray);
    final w = img.width, h = img.height;
    final upright = rotationDeg % 180 == 0 ? Size(w.toDouble(), h.toDouble()) : Size(h.toDouble(), w.toDouble());
    final out = <MarkerRole, MarkerSighting>{};
    var foreign = 0;
    try {
      for (var i = 0; i < ids.length; i++) {
        final role = roleOfId(ids[i]);
        if (role == null) {
          foreign++;
          continue;
        }
        final c = corners[i];
        if (c.length != 4) continue;
        out[role] = MarkerSighting(
          role,
          [for (final p in c) uprightPoint(p.x, p.y, rotationDeg, w, h)],
          upright,
        );
      }
    } finally {
      corners.dispose();
      ids.dispose();
      rejected.dispose();
    }
    foreignMarkers = foreign;
    return out;
  }

  /// Grey image of the frame: the Y plane on Android (NV21/YUV), luminance of BGRA on iOS.
  cv.Mat? _toGray(CameraImage img) {
    if (img.planes.isEmpty) return null;
    final w = img.width, h = img.height;
    var m = _gray;
    if (m == null || m.rows != h || m.cols != w) {
      m?.dispose();
      m = _gray = cv.Mat.create(rows: h, cols: w, type: cv.MatType.CV_8UC1);
    }
    final dst = m.data;
    final plane = img.planes.first;
    final src = plane.bytes;
    if (Platform.isIOS || plane.bytesPerPixel == 4) {
      final stride = plane.bytesPerRow;
      for (var y = 0; y < h; y++) {
        var s = y * stride, d = y * w;
        for (var x = 0; x < w; x++, s += 4, d++) {
          // BGRA → luma (integer BT.601)
          dst[d] = (src[s] * 29 + src[s + 1] * 150 + src[s + 2] * 77) >> 8;
        }
      }
    } else {
      final stride = plane.bytesPerRow == 0 ? w : plane.bytesPerRow;
      if (stride == w && src.length >= w * h) {
        dst.setRange(0, w * h, src);
      } else {
        for (var y = 0; y < h; y++) {
          dst.setRange(y * w, y * w + w, Uint8List.sublistView(src, y * stride, y * stride + w));
        }
      }
    }
    return m;
  }

  Future<void> close() async {
    _gray?.dispose();
    _gray = null;
    _detector.dispose();
  }
}
