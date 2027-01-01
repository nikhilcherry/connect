import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'plate_detector.dart';
import 'plate_reader.dart';
import 'plate_recognizer.dart';

/// What one camera frame showed.
class PlateLook {
  const PlateLook(this.boxes, this.width, this.height, this.plate, this.crop, this.ms);
  final List<PlateBox> boxes;

  /// Of the upright frame the boxes are in.
  final double width, height;

  /// The largest plate's text, when it reads as a real Indian plate.
  final String? plate;

  /// The largest plate's picture, for a second opinion.
  final Pixels? crop;
  final int ms;
}

/// Finds and reads number plates in camera frames, all the time, on another
/// core: the map on screen must not stutter while it works. Nothing it sees
/// leaves the phone.
class PlateWatch {
  PlateWatch._(this._isolate, this._to, this._from);
  final Isolate _isolate;
  final SendPort _to;
  final ReceivePort _from;
  Completer<PlateLook?>? _waiting;

  static Future<PlateWatch> start() async {
    final models = [
      for (final a in const [plateModelAsset, recognizerAsset]) (await rootBundle.load(a)).buffer.asUint8List(),
    ];
    final from = ReceivePort(), ready = Completer<SendPort>();
    late final PlateWatch w;
    from.listen((m) {
      if (m is SendPort) {
        ready.complete(m);
      } else if (m is PlateLook?) {
        final c = w._waiting;
        w._waiting = null;
        c?.complete(m);
      } else if (!ready.isCompleted) {
        ready.completeError(StateError('$m'));
      }
    });
    final iso = await Isolate.spawn(_work, (from.sendPort, models), onError: from.sendPort);
    w = PlateWatch._(iso, await ready.future.timeout(const Duration(seconds: 20)), from);
    return w;
  }

  bool get busy => _waiting != null;

  /// Null when the frame couldn't be looked at.
  Future<PlateLook?> look(CameraImage img, int rotation) {
    final c = _waiting = Completer<PlateLook?>();
    TransferableTypedData move(Uint8List b) => TransferableTypedData.fromList([b]);
    final p = img.planes;
    _to.send((move(p[0].bytes), move(p[1].bytes), move(p[2].bytes), img.width, img.height, p[0].bytesPerRow, p[1].bytesPerRow, p[1].bytesPerPixel ?? 1, rotation));
    return c.future.timeout(const Duration(seconds: 6), onTimeout: () {
      _waiting = null;
      return null;
    });
  }

  void stop() {
    _isolate.kill(priority: Isolate.immediate);
    _from.close();
    _waiting?.complete(null);
    _waiting = null;
  }
}

typedef _Frame = (TransferableTypedData, TransferableTypedData, TransferableTypedData, int, int, int, int, int, int);

void _work((SendPort, List<Uint8List>) start) {
  final (to, models) = start;
  final detector = PlateDetector.fromBytes(models[0]), reader = PlateRecognizer.fromBytes(models[1]);
  final inbox = ReceivePort();
  to.send(inbox.sendPort);
  inbox.listen((m) async {
    try {
      final sw = Stopwatch()..start();
      final (y, u, v, w, h, yRow, uvRow, uvPixel, rotation) = m as _Frame;
      final px = yuv420ToPixels(
        y: y.materialize().asUint8List(), u: u.materialize().asUint8List(), v: v.materialize().asUint8List(),
        width: w, height: h, yRowStride: yRow, uvRowStride: uvRow, uvPixelStride: uvPixel, rotation: rotation,
      );
      final boxes = await detector.detect(px, minScore: 0.4);
      PlateBox? big;
      for (final b in boxes) {
        if (b.score >= 0.45 && b.width >= 40 && (big == null || b.area > big.area)) big = b;
      }
      String? plate;
      Pixels? crop;
      if (big != null) {
        final read = reader.readBox(px, big).text;
        plate = isValidPlate(read) ? read : extractPlates(read).firstOrNull;
        crop = px.crop(big, pad: .12);
      }
      to.send(PlateLook(boxes, px.width.toDouble(), px.height.toDouble(), plate, crop, sw.elapsedMilliseconds));
    } catch (_) {
      to.send(null);
    }
  });
}

/// Believes a plate once it has been read the same way twice within a few
/// seconds: one misread letter would call a stranger's car.
class PlateVotes {
  static const _window = Duration(seconds: 4);
  final _reads = <(String, DateTime)>[];

  bool add(String plate, DateTime now) {
    _reads
      ..removeWhere((r) => now.difference(r.$2) > _window)
      ..add((plate, now));
    return _reads.where((r) => r.$1 == plate).length >= 2;
  }
}
