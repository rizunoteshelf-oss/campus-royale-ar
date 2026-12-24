import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../core/models.dart';

/// Normalized bounding box (0..1) in portrait screen coordinates.
class DetectedPersonBox {
  const DetectedPersonBox({
    required this.rect,
    required this.confidence,
  });

  final Rect rect;
  final double confidence;

  /// True if the screen center crosshair (0.5, 0.5) falls inside this person box.
  bool get coversCrosshair =>
      rect.contains(const Offset(0.5, 0.5));

  /// Top 28% of a detected person box counts as a headshot zone.
  bool get isCrosshairInHeadZone {
    if (!coversCrosshair) return false;
    final headBottom = rect.top + rect.height * 0.28;
    return 0.5 <= headBottom;
  }
}

/// On-device LiteRT / TFLite person detector using open-license EfficientDet-Lite0 INT8.
class PersonDetectorService {
  static const String modelAssetPath = 'assets/models/efficientdet_lite0.tflite';
  static const int inputSize = 320;
  static const double minScore = 0.48;
  static const int personClassId = 0;

  Interpreter? _interpreter;
  bool _isBusy = false;
  bool _isReady = false;
  DateTime _lastRunAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastInferenceMs = 0;
  String _statusLabel = 'AI LOADING';

  bool get isReady => _isReady;
  int get lastInferenceMs => _lastInferenceMs;
  String get statusLabel => _statusLabel;

  Future<bool> init() async {
    try {
      final options = InterpreterOptions()..threads = 2;
      _interpreter = await Interpreter.fromAsset(modelAssetPath, options: options);
      _isReady = true;
      _statusLabel = 'AI READY';
      return true;
    } catch (_) {
      _isReady = false;
      _statusLabel = 'AI OFF (RADAR)';
      return false;
    }
  }

  /// Processes a CameraImage at up to ~5 Hz to avoid thermal throttling.
  /// Returns detected person boxes (empty list if skipped, busy, or model unavailable).
  Future<List<DetectedPersonBox>?> processFrame(
    CameraImage image, {
    int sensorOrientationDeg = 90,
  }) async {
    final interp = _interpreter;
    if (!_isReady || interp == null || _isBusy) return null;

    final now = DateTime.now();
    if (now.difference(_lastRunAt).inMilliseconds < 180) return null;
    _lastRunAt = now;
    _isBusy = true;

    try {
      final sw = Stopwatch()..start();
      final input = _preprocessToRgb320(image, sensorOrientationDeg);
      if (input == null) return null;

      final inputTensor = _reshapeInput(input);
      // EfficientDet-Lite0 outputs:
      // 0: locations [1, 25, 4] (top, left, bottom, right)
      // 1: classes   [1, 25]
      // 2: scores    [1, 25]
      // 3: count     [1]
      final outTensors = interp.getOutputTensors();
      final maxDet = outTensors.isNotEmpty && outTensors[0].shape.length >= 2
          ? outTensors[0].shape[1]
          : 25;

      final locations = List.generate(
        1,
        (_) => List.generate(maxDet, (_) => List<double>.filled(4, 0.0)),
      );
      final classes = List.generate(1, (_) => List<double>.filled(maxDet, 0.0));
      final scores = List.generate(1, (_) => List<double>.filled(maxDet, 0.0));
      final count = List<double>.filled(1, 0.0);

      interp.runForMultipleInputs(
        [inputTensor],
        {
          0: locations,
          1: classes,
          2: scores,
          3: count,
        },
      );

      sw.stop();
      _lastInferenceMs = sw.elapsedMilliseconds;

      final numDet = count[0].round().clamp(0, maxDet);
      final results = <DetectedPersonBox>[];
      for (var i = 0; i < numDet; i++) {
        final cls = classes[0][i].round();
        final score = scores[0][i];
        if (cls != personClassId || score < minScore) continue;
        final box = locations[0][i];
        final top = box[0].clamp(0.0, 1.0);
        final left = box[1].clamp(0.0, 1.0);
        final bottom = box[2].clamp(0.0, 1.0);
        final right = box[3].clamp(0.0, 1.0);
        if (right <= left || bottom <= top) continue;
        results.add(
          DetectedPersonBox(
            rect: Rect.fromLTRB(left, top, right, bottom),
            confidence: score,
          ),
        );
      }
      _statusLabel = results.isNotEmpty
          ? 'LOCK x${results.length} • ${_lastInferenceMs}ms'
          : 'AI ${_lastInferenceMs}ms';
      return results;
    } catch (_) {
      return const [];
    } finally {
      _isBusy = false;
    }
  }

  /// Resolves the best [VisionHitTarget] overlapping the center crosshair.
  static VisionHitTarget? crosshairTarget(List<DetectedPersonBox> boxes) {
    DetectedPersonBox? best;
    for (final b in boxes) {
      if (!b.coversCrosshair) continue;
      if (best == null || b.confidence > best.confidence) {
        best = b;
      }
    }
    if (best == null) return null;
    return VisionHitTarget(
      confidence: best.confidence,
      isHeadshot: best.isCrosshairInHeadZone,
    );
  }

  /// Converts CameraX YUV_420_888 (or BGRA8888) into a 320x320 RGB Uint8List,
  /// applying basic rotation so upright people match portrait HUD coordinates.
  Uint8List? _preprocessToRgb320(CameraImage image, int rotationDeg) {
    final rgb = Uint8List(inputSize * inputSize * 3);
    final srcW = image.width;
    final srcH = image.height;

    if (image.format.group == ImageFormatGroup.bgra8888) {
      final bytes = image.planes[0].bytes;
      final rowStride = image.planes[0].bytesPerRow;
      for (var y = 0; y < inputSize; y++) {
        for (var x = 0; x < inputSize; x++) {
          final u = x / inputSize;
          final v = y / inputSize;
          final (sx, sy) = _mapRotated(u, v, srcW, srcH, rotationDeg);
          final idx = sy * rowStride + sx * 4;
          final out = (y * inputSize + x) * 3;
          rgb[out] = bytes[idx + 2];
          rgb[out + 1] = bytes[idx + 1];
          rgb[out + 2] = bytes[idx];
        }
      }
      return rgb;
    }

    if (image.planes.length < 3) return null;
    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];
    final yBytes = yPlane.bytes;
    final uBytes = uPlane.bytes;
    final vBytes = vPlane.bytes;
    final yRowStride = yPlane.bytesPerRow;
    final uvRowStride = uPlane.bytesPerRow;
    final uvPixelStride = uPlane.bytesPerPixel ?? 1;

    for (var y = 0; y < inputSize; y++) {
      for (var x = 0; x < inputSize; x++) {
        final uNorm = x / inputSize;
        final vNorm = y / inputSize;
        final (sx, sy) = _mapRotated(uNorm, vNorm, srcW, srcH, rotationDeg);
        final yIdx = sy * yRowStride + sx;
        final uvIdx = (sy >> 1) * uvRowStride + (sx >> 1) * uvPixelStride;
        if (yIdx >= yBytes.length ||
            uvIdx >= uBytes.length ||
            uvIdx >= vBytes.length) {
          continue;
        }
        final yp = yBytes[yIdx];
        final up = uBytes[uvIdx] - 128;
        final vp = vBytes[uvIdx] - 128;
        final r = (yp + (1.402 * vp)).round().clamp(0, 255);
        final g = (yp - (0.344136 * up) - (0.714136 * vp)).round().clamp(0, 255);
        final b = (yp + (1.772 * up)).round().clamp(0, 255);
        final out = (y * inputSize + x) * 3;
        rgb[out] = r;
        rgb[out + 1] = g;
        rgb[out + 2] = b;
      }
    }
    return rgb;
  }

  (int, int) _mapRotated(double u, double v, int srcW, int srcH, int deg) {
    final (ru, rv) = switch (deg % 360) {
      90 => (v, 1.0 - u),
      180 => (1.0 - u, 1.0 - v),
      270 => (1.0 - v, u),
      _ => (u, v),
    };
    final sx = (ru * (srcW - 1)).round().clamp(0, math.max(0, srcW - 1)).toInt();
    final sy = (rv * (srcH - 1)).round().clamp(0, math.max(0, srcH - 1)).toInt();
    return (sx, sy);
  }

  List<List<List<List<int>>>> _reshapeInput(Uint8List flatRgb) {
    var i = 0;
    return [
      List.generate(
        inputSize,
        (_) => List.generate(
          inputSize,
          (_) => [flatRgb[i++], flatRgb[i++], flatRgb[i++]],
        ),
      ),
    ];
  }

  void dispose() {
    _isReady = false;
    try {
      _interpreter?.close();
    } catch (_) {}
    _interpreter = null;
  }
}
