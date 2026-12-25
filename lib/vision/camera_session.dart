import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';


/// Owns the phone's back camera: live preview, a frame stream for ArUco tracking, and
/// video recording of a test (frames keep flowing while recording).
class CameraSession extends ChangeNotifier {
  CameraController? controller;
  String? error;
  bool _busy = false;
  bool _streaming = false;
  DateTime _lastFrame = DateTime.fromMillisecondsSinceEpoch(0);

  /// Called with a raw frame and the rotation that makes it upright. The next frame is
  /// not delivered until the returned future completes (frames in between are dropped).
  Future<void> Function(CameraImage image, int rotationDeg)? onFrame;

  /// Frames analysed per second (for the status line).
  double fps = 0;

  static const _minInterval = Duration(milliseconds: 50);

  bool get isReady => controller?.value.isInitialized ?? false;
  bool get isRecording => controller?.value.isRecordingVideo ?? false;

  /// Width / height of the upright landscape frame.
  double get aspectRatio {
    final c = controller;
    if (c == null || !c.value.isInitialized) return 16 / 9;
    final a = c.value.aspectRatio;
    return a >= 1 ? a : 1 / a;
  }

  /// Rotation from the sensor image to the upright landscape frame (phone held landscape-left).
  int get rotationDeg {
    final s = controller?.description.sensorOrientation ?? 90;
    return (s - 90 + 360) % 360;
  }

  Future<void> init({bool highResolution = false}) async {
    error = null;
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) throw CameraException('no_camera', 'Telefonda kamera bulunamadı');
      final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      final c = CameraController(
        back,
        // Small markers need detail: 1080p by default, the sensor maximum on request.
        highResolution ? ResolutionPreset.max : ResolutionPreset.veryHigh,
        enableAudio: false,
        imageFormatGroup: Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.nv21,
      );
      controller = c;
      await c.initialize();
      try {
        await c.lockCaptureOrientation(DeviceOrientation.landscapeLeft);
      } catch (_) {}
      notifyListeners();
    } on CameraException catch (e) {
      error = e.code == 'CameraAccessDenied' || e.code == 'CameraAccessDeniedWithoutPrompt'
          ? 'Kamera izni verilmedi. Ayarlar’dan kamera iznini açın.'
          : (e.description ?? e.code);
      notifyListeners();
    } catch (e) {
      error = e.toString();
      notifyListeners();
    }
  }

  void _process(CameraImage img) {
    final now = DateTime.now();
    if (_busy || onFrame == null || now.difference(_lastFrame) < _minInterval) return;
    _busy = true;
    final dt = now.difference(_lastFrame).inMicroseconds / 1e6;
    if (dt > 0 && dt < 2) fps = fps == 0 ? 1 / dt : fps * 0.9 + 0.1 / dt;
    _lastFrame = now;
    onFrame!(img, rotationDeg).catchError((Object _) {}).whenComplete(() => _busy = false);
  }

  Future<void> startStream() async {
    final c = controller;
    if (c == null || !c.value.isInitialized || _streaming || c.value.isRecordingVideo) return;
    await c.startImageStream(_process);
    _streaming = true;
  }

  Future<void> stopStream() async {
    final c = controller;
    if (c == null || !_streaming) return;
    try {
      if (c.value.isStreamingImages && !c.value.isRecordingVideo) await c.stopImageStream();
    } catch (_) {}
    _streaming = false;
  }

  /// Starts recording; frame analysis continues through the recording callback.
  Future<bool> startRecording() async {
    final c = controller;
    if (c == null || !c.value.isInitialized) return false;
    await stopStream();
    try {
      await c.startVideoRecording(onAvailable: _process);
      _streaming = true;
      notifyListeners();
      return true;
    } catch (e) {
      error = 'Video kaydı başlatılamadı: $e';
      await startStream();
      notifyListeners();
      return false;
    }
  }

  /// Stops recording and returns the video file (null when nothing was recorded).
  Future<File?> stopRecording() async {
    final c = controller;
    if (c == null || !c.value.isRecordingVideo) return null;
    try {
      final x = await c.stopVideoRecording();
      _streaming = false;
      notifyListeners();
      return File(x.path);
    } catch (e) {
      _streaming = false;
      error = 'Video kaydı durdurulamadı: $e';
      notifyListeners();
      return null;
    }
  }

  @override
  void dispose() {
    final c = controller;
    controller = null;
    onFrame = null;
    if (c != null) {
      () async {
        try {
          if (c.value.isRecordingVideo) await c.stopVideoRecording();
          if (c.value.isStreamingImages) await c.stopImageStream();
        } catch (_) {}
        await c.dispose();
      }();
    }
    super.dispose();
  }
}
