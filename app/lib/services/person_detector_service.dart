import 'dart:isolate';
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
  bool get coversCrosshair => rect.contains(const Offset(0.5, 0.5));

  /// Top 28% of a detected person box counts as a headshot zone.
  bool get isCrosshairInHeadZone {
    if (!coversCrosshair) return false;
    final headBottom = rect.top + rect.height * 0.28;
    return 0.5 <= headBottom;
  }
}

class _FramePacket {
  const _FramePacket({
    required this.interpreterAddress,
    required this.width,
    required this.height,
    required this.rotationDeg,
    required this.isBgra,
    required this.yBytes,
    required this.uBytes,
    required this.vBytes,
    required this.yRowStride,
    required this.uvRowStride,
    required this.uvPixelStride,
    required this.maxDet,
    required this.minScore,
    required this.personClassId,
  });

  final int interpreterAddress;
  final int width;
  final int height;
  final int rotationDeg;
  final bool isBgra;
  final Uint8List yBytes;
  final Uint8List uBytes;
  final Uint8List vBytes;
  final int yRowStride;
  final int uvRowStride;
  final int uvPixelStride;
  final int maxDet;
  final double minScore;
  final int personClassId;
}

class _IsolateInferenceResult {
  const _IsolateInferenceResult(this.rawBoxes, this.inferenceMs);

  /// Flat list of `[top, left, bottom, right, score]` tuples.
  final List<double> rawBoxes;
  final int inferenceMs;
}

/// Pure top-level function executed on a background Dart Isolate so the
/// main camera/UI thread never stalls during YUV->RGB or TFLite inference.
_IsolateInferenceResult _runInferenceOnIsolate(_FramePacket p) {
  const inputSize = PersonDetectorService.inputSize;
  final sw = Stopwatch()..start();

  // Reuse flat contiguous Uint8List matching [1, 320, 320, 3].
  final rgb = Uint8List(inputSize * inputSize * 3);
  final srcW = p.width;
  final srcH = p.height;
  final rot = p.rotationDeg % 360;

  int clampX(double ru) =>
      (ru * (srcW - 1)).round().clamp(0, math.max(0, srcW - 1)).toInt();
  int clampY(double rv) =>
      (rv * (srcH - 1)).round().clamp(0, math.max(0, srcH - 1)).toInt();

  if (p.isBgra) {
    final bytes = p.yBytes;
    final rowStride = p.yRowStride;
    for (var y = 0; y < inputSize; y++) {
      final v = y / inputSize;
      for (var x = 0; x < inputSize; x++) {
        final u = x / inputSize;
        final (ru, rv) = switch (rot) {
          90 => (v, 1.0 - u),
          180 => (1.0 - u, 1.0 - v),
          270 => (1.0 - v, u),
          _ => (u, v),
        };
        final idx = clampY(rv) * rowStride + clampX(ru) * 4;
        final out = (y * inputSize + x) * 3;
        rgb[out] = bytes[idx + 2];
        rgb[out + 1] = bytes[idx + 1];
        rgb[out + 2] = bytes[idx];
      }
    }
  } else {
    final yBytes = p.yBytes;
    final uBytes = p.uBytes;
    final vBytes = p.vBytes;
    final yRowStride = p.yRowStride;
    final uvRowStride = p.uvRowStride;
    final uvPixelStride = p.uvPixelStride;
    final yLen = yBytes.length;
    final uLen = uBytes.length;
    final vLen = vBytes.length;

    for (var y = 0; y < inputSize; y++) {
      final vNorm = y / inputSize;
      for (var x = 0; x < inputSize; x++) {
        final uNorm = x / inputSize;
        final (ru, rv) = switch (rot) {
          90 => (vNorm, 1.0 - uNorm),
          180 => (1.0 - uNorm, 1.0 - vNorm),
          270 => (1.0 - vNorm, uNorm),
          _ => (uNorm, vNorm),
        };
        final sx = clampX(ru);
        final sy = clampY(rv);
        final yIdx = sy * yRowStride + sx;
        final uvIdx = (sy >> 1) * uvRowStride + (sx >> 1) * uvPixelStride;
        if (yIdx >= yLen || uvIdx >= uLen || uvIdx >= vLen) continue;
        final yp = yBytes[yIdx];
        final up = uBytes[uvIdx] - 128;
        final vp = vBytes[uvIdx] - 128;
        final out = (y * inputSize + x) * 3;
        rgb[out] = (yp + (1.402 * vp)).round().clamp(0, 255).toInt();
        rgb[out + 1] =
            (yp - (0.344136 * up) - (0.714136 * vp)).round().clamp(0, 255).toInt();
        rgb[out + 2] = (yp + (1.772 * up)).round().clamp(0, 255).toInt();
      }
    }
  }

  final interp = Interpreter.fromAddress(p.interpreterAddress);
  final maxDet = p.maxDet;
  final locations = Float32List(maxDet * 4);
  final classes = Float32List(maxDet);
  final scores = Float32List(maxDet);
  final count = Float32List(1);

  interp.runForMultipleInputs(
    [rgb.buffer],
    {
      0: locations.buffer,
      1: classes.buffer,
      2: scores.buffer,
      3: count.buffer,
    },
  );

  sw.stop();
  final numDet = count[0].round().clamp(0, maxDet);
  final raw = <double>[];
  for (var i = 0; i < numDet; i++) {
    final cls = classes[i].round();
    final score = scores[i];
    if (cls != p.personClassId || score < p.minScore) continue;
    final top = locations[i * 4].clamp(0.0, 1.0);
    final left = locations[i * 4 + 1].clamp(0.0, 1.0);
    final bottom = locations[i * 4 + 2].clamp(0.0, 1.0);
    final right = locations[i * 4 + 3].clamp(0.0, 1.0);
    if (right <= left || bottom <= top) continue;
    raw
      ..add(top)
      ..add(left)
      ..add(bottom)
      ..add(right)
      ..add(score);
  }
  return _IsolateInferenceResult(raw, sw.elapsedMilliseconds);
}

/// On-device LiteRT / TFLite person detector using open-license EfficientDet-Lite0 INT8.
/// Runs YUV->RGB preprocessing and inference completely off the UI thread.
class PersonDetectorService {
  static const String modelAssetPath = 'assets/models/efficientdet_lite0.tflite';
  static const int inputSize = 320;
  static const double minScore = 0.48;
  static const int personClassId = 0;
  static const int minIntervalMs = 350; // ~3 Hz smooth tracking without overheating

  Interpreter? _interpreter;
  int _maxDet = 25;
  bool _isBusy = false;
  bool _isReady = false;
  bool _isEnabled = true;
  DateTime _lastRunAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastInferenceMs = 0;
  String _statusLabel = 'AI LOADING';

  bool get isReady => _isReady;
  bool get isBusy => _isBusy;
  bool get isEnabled => _isEnabled;
  int get lastInferenceMs => _lastInferenceMs;
  String get statusLabel => _isEnabled ? _statusLabel : 'AI OFF';

  void toggleEnabled() {
    _isEnabled = !_isEnabled;
    if (!_isEnabled) _statusLabel = 'AI OFF';
  }

  Future<bool> init() async {
    try {
      final options = InterpreterOptions()..threads = 2;
      final interp = await Interpreter.fromAsset(modelAssetPath, options: options);
      final outTensors = interp.getOutputTensors();
      if (outTensors.isNotEmpty && outTensors[0].shape.length >= 2) {
        _maxDet = outTensors[0].shape[1];
      }
      _interpreter = interp;
      _isReady = true;
      _statusLabel = 'AI READY';
      return true;
    } catch (_) {
      _isReady = false;
      _statusLabel = 'AI OFF (RADAR)';
      return false;
    }
  }

  /// Fast early-exit check so camera stream drops excess frames without copying bytes.
  bool shouldAcceptFrame() {
    if (!_isEnabled || !_isReady || _interpreter == null || _isBusy) {
      return false;
    }
    final now = DateTime.now();
    return now.difference(_lastRunAt).inMilliseconds >= minIntervalMs;
  }

  /// Copies frame planes and runs preprocessing + TFLite inference on a background Isolate.
  Future<List<DetectedPersonBox>?> processFrame(
    CameraImage image, {
    int sensorOrientationDeg = 90,
  }) async {
    final interp = _interpreter;
    if (interp == null || !shouldAcceptFrame()) return null;

    final isBgra = image.format.group == ImageFormatGroup.bgra8888;
    if (!isBgra && image.planes.length < 3) return null;

    _lastRunAt = DateTime.now();
    _isBusy = true;

    try {
      // Snapshot bytes immediately so CameraX can recycle its buffer without stalling.
      final packet = _FramePacket(
        interpreterAddress: interp.address,
        width: image.width,
        height: image.height,
        rotationDeg: sensorOrientationDeg,
        isBgra: isBgra,
        yBytes: Uint8List.fromList(image.planes[0].bytes),
        uBytes: isBgra ? Uint8List(0) : Uint8List.fromList(image.planes[1].bytes),
        vBytes: isBgra ? Uint8List(0) : Uint8List.fromList(image.planes[2].bytes),
        yRowStride: image.planes[0].bytesPerRow,
        uvRowStride: isBgra ? 0 : image.planes[1].bytesPerRow,
        uvPixelStride: isBgra ? 0 : (image.planes[1].bytesPerPixel ?? 1),
        maxDet: _maxDet,
        minScore: minScore,
        personClassId: personClassId,
      );

      final result = await Isolate.run(() => _runInferenceOnIsolate(packet));
      _lastInferenceMs = result.inferenceMs;

      final boxes = <DetectedPersonBox>[];
      final raw = result.rawBoxes;
      for (var i = 0; i + 4 < raw.length; i += 5) {
        boxes.add(
          DetectedPersonBox(
            rect: Rect.fromLTRB(raw[i + 1], raw[i], raw[i + 3], raw[i + 2]),
            confidence: raw[i + 4],
          ),
        );
      }
      _statusLabel = boxes.isNotEmpty
          ? 'LOCK x${boxes.length} • ${_lastInferenceMs}ms'
          : 'AI ${_lastInferenceMs}ms';
      return boxes;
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

  void dispose() {
    _isReady = false;
    try {
      _interpreter?.close();
    } catch (_) {}
    _interpreter = null;
  }
}
