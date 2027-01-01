import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n.dart';
import '../services/plate_detector.dart';
import '../services/plate_reader.dart';
import '../services/plate_watch.dart';
import '../theme.dart';

/// The camera, on the whole time this is on screen, reading every number plate
/// it sees. [onPlate] gets each plate it is sure of, again and again while the
/// plate stays in view.
class PlateCamera extends StatefulWidget {
  const PlateCamera({super.key, required this.onPlate, this.status, this.connected});
  final ValueChanged<String> onPlate;

  /// What to say about the plate being looked at.
  final String? Function(String plate)? status;
  final bool Function(String plate)? connected;

  /// True while another screen needs the phone's one camera (to scan a QR).
  static final paused = ValueNotifier<bool>(false);

  /// Drawn in place of the camera where there is none.
  @visibleForTesting
  static Widget? standIn;

  @override
  State<PlateCamera> createState() => _PlateCameraState();
}

class _PlateCameraState extends State<PlateCamera> with WidgetsBindingObserver {
  CameraController? _cam;
  PlateWatch? _watch;
  final _votes = PlateVotes();
  PlateLook? _look;
  String? _plate;
  DateTime _plateAt = DateTime(0), _lastFrame = DateTime(0), _lastSecond = DateTime(0);
  bool _opening = false, _secondBusy = false, _awake = true, _gone = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (PlateCamera.standIn != null) return;
    WidgetsBinding.instance.addObserver(this);
    PlateCamera.paused.addListener(_settle);
    _settle();
  }

  @override
  void dispose() {
    _gone = true;
    WidgetsBinding.instance.removeObserver(this);
    PlateCamera.paused.removeListener(_settle);
    unawaited(_close());
    _watch?.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A permission question makes the app inactive, not hidden: leave the camera be.
    if (state == AppLifecycleState.resumed) {
      _awake = true;
    } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _awake = false;
    }
    _settle();
  }

  /// Opens or closes the camera to match what is wanted now.
  Future<void> _settle() async {
    if (_opening) return;
    final want = !_gone && _awake && !PlateCamera.paused.value;
    if (want == (_cam != null)) return;
    _opening = true;
    try {
      want ? await _open() : await _close();
    } finally {
      _opening = false;
    }
    if (!_gone && (_awake && !PlateCamera.paused.value) != (_cam != null) && _error == null) unawaited(_settle());
  }

  Future<void> _close() async {
    final cam = _cam;
    _cam = null;
    _look = null;
    if (!_gone) setState(() {});
    if (cam == null) return;
    try {
      if (cam.value.isStreamingImages) await cam.stopImageStream();
    } catch (_) {}
    await cam.dispose().catchError((Object _) {});
  }

  Future<void> _open() async {
    CameraController? cam;
    try {
      _error = null;
      final cams = await availableCameras();
      final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      cam = CameraController(back, ResolutionPreset.high, enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      await cam.initialize();
      _watch ??= await PlateWatch.start();
      if (_gone) return await cam.dispose();
      await cam.startImageStream((img) => _frame(img, back.sensorOrientation));
      setState(() => _cam = cam);
    } catch (e) {
      debugPrint('plate camera: $e');
      await cam?.dispose().catchError((Object _) {});
      if (!_gone) setState(() => _error = tr('The camera isn\'t available. Tap to try again.'));
    }
  }

  Future<void> _frame(CameraImage img, int rotation) async {
    final now = DateTime.now(), w = _watch;
    if (w == null || w.busy || now.difference(_lastFrame) < const Duration(milliseconds: 220)) return;
    _lastFrame = now;
    final look = await w.look(img, rotation);
    if (_gone || look == null) return;
    setState(() => _look = look);
    if (look.plate != null) _read(look.plate!);
    // Asked now and then even when ours is sure: it may be surely wrong. Both
    // readings are called; a plate that was misread just doesn't answer.
    if (look.crop != null && !_secondBusy && now.difference(_lastSecond) > const Duration(milliseconds: 900)) {
      unawaited(_secondOpinion(look.crop!));
    }
  }

  void _read(String plate) {
    if (!_votes.add(plate, DateTime.now()) || _gone) return;
    widget.onPlate(plate);
    // A car that answered stays on show over a different reading of its plate.
    final now = DateTime.now(), shown = _plate;
    if (shown != null && shown != plate && now.difference(_plateAt) < const Duration(seconds: 5) && (widget.connected?.call(shown) ?? false)) return;
    setState(() {
      _plate = plate;
      _plateAt = now;
    });
  }

  /// ML Kit reads some plates that our own reader can't.
  Future<void> _secondOpinion(Pixels crop) async {
    _secondBusy = true;
    _lastSecond = DateTime.now();
    final reader = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final f = File('${(await getTemporaryDirectory()).path}/plate_look.png');
      final w = crop.width.toDouble(), h = crop.height.toDouble();
      await f.writeAsBytes(await crop.cropPng(PlateBox(0, 0, w, h, 1), pad: 0));
      final text = (await reader.processImage(InputImage.fromFile(f))).text;
      await f.delete();
      final p = extractPlates(text).firstOrNull;
      if (p != null) _read(p);
    } catch (e) {
      debugPrint('second opinion: $e');
    } finally {
      await reader.close();
      _secondBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cam = _cam, look = _look;
    final plate = _plate != null && DateTime.now().difference(_plateAt) < const Duration(seconds: 6) ? _plate : null;
    final note = plate != null ? widget.status?.call(plate) : null;
    return ClipRRect(
      borderRadius: BorderRadius.circular(DL.rCard),
      child: ColoredBox(
        color: DL.ink,
        child: Stack(fit: StackFit.expand, children: [
          if (PlateCamera.standIn != null)
            PlateCamera.standIn!
          else if (cam != null && cam.value.isInitialized)
            FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                // The preview arrives sideways; upright it is taller than wide.
                width: cam.value.previewSize!.height,
                height: cam.value.previewSize!.width,
                child: Stack(fit: StackFit.expand, children: [
                  CameraPreview(cam),
                  if (look != null) CustomPaint(painter: _Boxes(look, sure: plate != null)),
                ]),
              ),
            )
          else
            InkWell(
              onTap: _error == null ? null : _settle,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 40),
                  child: _error == null
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: DL.onDark))
                      : Text(_error!, textAlign: TextAlign.center, style: DLText.small.copyWith(color: DL.onDark)),
                ),
              ),
            ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              color: DL.ink.withValues(alpha: .78),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (plate != null) Text(plate, style: DLText.strong.copyWith(color: DL.onDark, letterSpacing: .5)),
                Text(
                  note ?? (look != null && look.boxes.isNotEmpty ? tr('Reading the plate…') : tr('Looking for number plates')),
                  textAlign: TextAlign.center,
                  style: DLText.small.copyWith(color: DL.onDark, fontSize: 11.5),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Boxes extends CustomPainter {
  _Boxes(this.look, {required this.sure});
  final PlateLook look;
  final bool sure;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / look.width, sy = size.height / look.height;
    final p = Paint()..style = PaintingStyle.stroke..strokeWidth = size.width / 90..color = sure ? const Color(0xFF3DDC97) : Colors.white;
    for (final b in look.boxes) {
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(b.left * sx, b.top * sy, b.right * sx, b.bottom * sy).inflate(size.width / 100), Radius.circular(size.width / 60)), p);
    }
  }

  @override
  bool shouldRepaint(_Boxes old) => old.look != look || old.sure != sure;
}
