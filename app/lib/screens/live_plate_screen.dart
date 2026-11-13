import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import '../data/app_state.dart';
import '../l10n.dart';
import '../main.dart';
import '../services/auto_scan.dart';
import '../services/plate_detector.dart';
import '../services/plate_reader.dart';
import '../services/scene_situation.dart';
import '../services/situation.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Live camera view: our own plate detector runs on every few frames, on the
/// phone, and draws a box on each plate it sees. Nothing leaves the phone
/// while you look around; tapping a box photographs it, reads it and returns
/// the plate to the previous screen, which does the one and only lookup.
///
/// With [auto] on (the default) nobody has to tap: when a plate has been held
/// steady for a moment the phone photographs it, reads it, asks Connect
/// whether that car is on it and, if so, works out from the same photo what to
/// tell the owner (damage, a blocked gate, a tow truck) and sends it after a
/// five second countdown that the person can cancel. Nothing is sent for a
/// car that is not on Connect, or when the camera sees nothing to report and
/// the person has not picked a reason.
class LivePlateScreen extends StatefulWidget {
  const LivePlateScreen({super.key, this.auto = true});

  final bool auto;

  @override
  State<LivePlateScreen> createState() => _LivePlateScreenState();
}

class _LivePlateScreenState extends State<LivePlateScreen> with WidgetsBindingObserver {
  CameraController? _cam;
  PlateDetector? _detector;
  List<PlateBox> _boxes = const [];
  Size _frame = Size.zero; // size of the upright frame the boxes are in
  String? _error;
  bool _busy = false;
  bool _reading = false;
  int _ms = 0; // last detection time, shown so the speed is visible
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  late bool _auto = widget.auto;
  final _steady = PlateSteady();
  final _memory = PlateMemory();
  DateTime _retryAt = DateTime.fromMillisecondsSinceEpoch(0);
  _Found? _found; // a Connect car the phone has just identified
  Timer? _timer;
  int _secs = 0;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    final cam = _cam;
    _cam = null;
    if (cam != null) {
      cam.stopImageStream().catchError((_) {}).whenComplete(cam.dispose);
    }
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final cams = await availableCameras();
      final back = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cams.first);
      final cam = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await cam.initialize();
      _detector = await PlateDetector.load();
      if (!mounted) {
        await cam.dispose();
        return;
      }
      setState(() => _cam = cam);
      await cam.startImageStream((img) => _onFrame(img, back.sensorOrientation));
    } catch (e) {
      debugPrint('live view failed: $e');
      if (mounted) setState(() => _error = tr('The camera isn\'t available.'));
    }
  }

  Future<void> _onFrame(CameraImage img, int rotation) async {
    final now = DateTime.now();
    if (_busy || _reading || now.difference(_last).inMilliseconds < 250 || _detector == null) return;
    _busy = true;
    _last = now;
    try {
      final sw = Stopwatch()..start();
      final px = yuv420ToPixels(
        y: img.planes[0].bytes,
        u: img.planes[1].bytes,
        v: img.planes[2].bytes,
        width: img.width,
        height: img.height,
        yRowStride: img.planes[0].bytesPerRow,
        uvRowStride: img.planes[1].bytesPerRow,
        uvPixelStride: img.planes[1].bytesPerPixel ?? 1,
        rotation: rotation,
      );
      final boxes = await _detector!.detect(px, minScore: 0.4);
      if (mounted) {
        setState(() {
          _boxes = boxes;
          _frame = Size(px.width.toDouble(), px.height.toDouble());
          _ms = sw.elapsedMilliseconds;
        });
        if (_auto && _found == null && now.isAfter(_retryAt) && _steady.feed(boxes, _frame)) {
          unawaited(_autoScan());
        }
      }
    } catch (e) {
      debugPrint('frame failed: $e');
    } finally {
      _busy = false;
    }
  }

  Future<void> _resume() async {
    final cam = _cam;
    if (cam == null || !mounted || cam.value.isStreamingImages) return;
    _steady.reset();
    try {
      await cam.startImageStream((img) => _onFrame(img, cam.description.sensorOrientation));
    } catch (e) {
      debugPrint('resume failed: $e');
    }
  }

  void _say(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// A plate has been steady: read it, look it up, and read the scene.
  Future<void> _autoScan() async {
    final cam = _cam;
    if (cam == null || _reading) return;
    setState(() => _reading = true);
    var holdFrame = false; // true while the found-car panel owns the screen
    try {
      await cam.stopImageStream();
      final shot = await cam.takePicture();
      final file = File(shot.path);
      final plates = (await readPlatesInPhoto(file)).plates.where((p) => !_memory.has(p)).toList();
      if (plates.isEmpty || !mounted) {
        _retryAt = DateTime.now().add(const Duration(seconds: 2));
        return;
      }
      final plate = plates.first;
      final code = await AppScope.read(context).findTagByPlate(plate);
      if (!mounted) return;
      _memory.add(plate); // found or not, do not ask again about this car for a while
      if (code == null) {
        _say(tr('That car isn\'t on Connect yet. Nothing was sent and nobody was told.'));
        return;
      }
      final situation = await situationOfPhoto(file);
      if (!mounted) return;
      holdFrame = true;
      setState(() => _found = _Found(plate, code, situation));
      if (situation != null) _countdown();
    } catch (e) {
      debugPrint('auto scan failed: $e');
      _retryAt = DateTime.now().add(const Duration(seconds: 5));
      _say(AppState.isNetworkError(e) ? tr('No signal here') : tr('Couldn\'t read that plate. Get a bit closer and try again.'));
    } finally {
      if (mounted) setState(() => _reading = false);
      if (!holdFrame) await _resume();
    }
  }

  void _countdown() {
    _timer?.cancel();
    setState(() => _secs = 5);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted || _found == null) return t.cancel();
      if (_secs <= 1) {
        t.cancel();
        final f = _found!;
        unawaited(_send(f.situation!.kind, tr(f.situation!.note)));
      } else {
        setState(() => _secs--);
      }
    });
  }

  Future<void> _cancel() async {
    _timer?.cancel();
    setState(() => _found = null);
    await _resume();
  }

  Future<void> _send(String kind, String note) async {
    final f = _found;
    if (f == null || _sending) return;
    _timer?.cancel();
    setState(() => _sending = true);
    try {
      await AppScope.read(context).sendPlateAlert(plate: f.plate, code: f.code, kind: kind, note: note);
      _say(tr('Message sent to the owner.'));
    } catch (e) {
      _memory.forget(f.plate); // it never went; let the next look try again
      if (!mounted) return;
      if (AppState.isNetworkError(e)) {
        _say(tr('No signal here'));
      } else {
        showError(context, e);
      }
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _found = null;
        });
      }
      await _resume();
    }
  }

  /// Photographs the scene, reads the plate in it, and hands it back.
  Future<void> _pick() async {
    final cam = _cam;
    if (cam == null || _reading || _found != null || _boxes.isEmpty) return;
    setState(() => _reading = true);
    try {
      await cam.stopImageStream();
      final shot = await cam.takePicture();
      final reading = await readPlatesInPhoto(File(shot.path));
      if (!mounted) return;
      if (reading.plates.isNotEmpty) {
        Navigator.of(context).pop(reading.plates.first);
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Couldn\'t read that plate. Get a bit closer and try again.'))));
      await cam.startImageStream((img) => _onFrame(img, cam.description.sensorOrientation));
    } catch (e) {
      debugPrint('pick failed: $e');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  /// What the phone found: the car, what it will say, and the way to stop it.
  Widget _panel(_Found f) {
    final sit = f.situation;
    // With nothing seen, the person picks; the reasons and their wording are fixed.
    final choices = <(String kind, String label, String note)>[
      ('blocking', tr('Blocking a car'), tr('Your car is blocking the way. Could you move it?')),
      ('lights_on', tr('Lights are on'), tr('Your car\'s lights are on.')),
      ('window_open', tr('Window or door open'), tr('A window or door of your car is open.')),
    ];
    return Container(
      width: double.infinity,
      color: DL.ink,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text(tr('{plate} is on Connect', {'plate': f.plate}), style: DLText.body.copyWith(color: DL.onDark, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        if (sit != null) ...[
          Text(sit.urgency == Urgency.high ? tr('Looks urgent') : tr('Suggested message'), style: DLText.small.copyWith(color: DL.onDarkMuted, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(tr(sit.note), style: DLText.body.copyWith(color: DL.onDark)),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: OutlinedButton(style: OutlinedButton.styleFrom(foregroundColor: DL.onDark, side: const BorderSide(color: DL.onDarkMuted)), onPressed: _sending ? null : _cancel, child: Text(tr('Cancel')))),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: _sending ? null : () => _send(sit.kind, tr(sit.note)),
                child: Text(_sending ? tr('Sending…') : tr('Send now ({s})', {'s': _secs})),
              ),
            ),
          ]),
        ] else ...[
          Text(tr('Nothing obvious to report from the camera. Pick what to tell the owner.'), style: DLText.body.copyWith(color: DL.onDark)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in choices) ActionChip(label: Text(c.$2), onPressed: _sending ? null : () => _send(c.$1, c.$3)),
            ActionChip(label: Text(tr('Cancel')), onPressed: _sending ? null : _cancel),
          ]),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cam = _cam;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: Text(tr('Live plate view'))),
      body: SafeArea(
        child: _error != null
            ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, style: DLText.body.copyWith(color: DL.onDark))))
            : cam == null || !cam.value.isInitialized
                ? const Center(child: CircularProgressIndicator())
                : Column(children: [
                    Expanded(
                      child: LayoutBuilder(builder: (context, c) {
                        // The preview is upright; its aspect ratio is height/width of the sensor frame.
                        final ar = 1 / cam.value.aspectRatio;
                        return Center(
                          child: AspectRatio(
                            aspectRatio: ar,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: _pick,
                              child: Stack(fit: StackFit.expand, children: [
                                CameraPreview(cam),
                                if (_frame != Size.zero) CustomPaint(painter: _BoxPainter(_boxes, _frame)),
                                if (_reading) const ColoredBox(color: Color(0x88000000), child: Center(child: CircularProgressIndicator())),
                              ]),
                            ),
                          ),
                        );
                      }),
                    ),
                    if (_found != null)
                      _panel(_found!)
                    else ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: Text(
                          _auto
                              ? (_reading ? tr('Reading the plate…') : _boxes.isEmpty ? tr('Point the camera at a number plate') : tr('Hold steady. It scans by itself.'))
                              : (_boxes.isEmpty ? tr('Point the camera at a number plate') : tr('{n} in view. Tap to read it.', {'n': _boxes.length})),
                          textAlign: TextAlign.center,
                          style: DLText.body.copyWith(color: DL.onDark, fontWeight: FontWeight.w700),
                        ),
                      ),
                      SwitchListTile(
                        value: _auto,
                        onChanged: (v) => setState(() {
                          _auto = v;
                          _steady.reset();
                        }),
                        title: Text(tr('Auto-message'), style: DLText.body.copyWith(color: DL.onDark)),
                        subtitle: Text(tr('Reads the plate, and if that car is on Connect, tells the owner what the camera sees.'), style: DLText.small.copyWith(color: DL.onDarkMuted)),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          _ms == 0 ? '' : tr('Detected on this phone in {ms} ms', {'ms': _ms}),
                          style: DLText.small.copyWith(color: DL.onDarkMuted),
                        ),
                      ),
                    ],
                  ]),
      ),
    );
  }
}

/// A Connect car the live view just identified, and what the phone saw.
class _Found {
  const _Found(this.plate, this.code, this.situation);
  final String plate;
  final String code;
  final Situation? situation;
}

class _BoxPainter extends CustomPainter {
  _BoxPainter(this.boxes, this.frame);
  final List<PlateBox> boxes;
  final Size frame;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / frame.width, sy = size.height / frame.height;
    final stroke = Paint()
      ..color = DL.violet
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    final fill = Paint()..color = DL.violet.withValues(alpha: 0.18);
    for (final b in boxes) {
      final r = Rect.fromLTRB(b.left * sx, b.top * sy, b.right * sx, b.bottom * sy);
      canvas.drawRect(r, fill);
      canvas.drawRect(r, stroke);
    }
  }

  @override
  bool shouldRepaint(_BoxPainter old) => old.boxes != boxes || old.frame != frame;
}
