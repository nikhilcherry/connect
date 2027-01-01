import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../config.dart';
import '../l10n.dart';
import '../main.dart';
import '../services/trip_share.dart' show LocationUnavailable;
import '../services/plate_reader.dart' show isValidPlate;
import '../services/v2v.dart';
import '../services/v2v_direct.dart';
import '../services/v2v_logic.dart';
import '../services/v2v_radio.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/plate_camera.dart';
import 'drive_screen.dart';

String metresText(double m) => m >= 950 ? tr('{n} km', {'n': (m / 1000).toStringAsFixed(1)}) : tr('{n} m', {'n': m < 20 ? m.round() : (m / 10).round() * 10});

String warningText(V2vWarning w) => switch (w.kind) {
      WarningKind.braking => tr('Hard braking ahead'),
      WarningKind.stopped => tr('Stopped car ahead'),
      WarningKind.hazard => tr(w.car.hazard!.label),
    };

/// Starting a drive and connecting by QR, shared by the map and the diagram page.
mixin V2vActions<T extends StatefulWidget> on State<T> {
  final v2v = V2v.instance;
  bool starting = false;

  /// Whether the others can be told who this is.
  bool get known => AppScope.read(context).vehicle != null || v2v.carName.isNotEmpty && isValidPlate(v2v.carPlate);

  /// The latest message replaces the one before; a driver shouldn't wait for old news.
  void say(String msg, [Duration duration = const Duration(seconds: 4)]) => ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(msg), duration: duration));

  Future<bool> start() async {
    if (v2v.running) return true;
    if (starting) return false;
    if (!known) return false; // the map page asks (DriveSetup)
    setState(() => starting = true);
    try {
      await v2v.start(AppScope.read(context));
    } on LocationUnavailable {
      if (mounted) say(tr('Turn on location so the other cars can see where you are.'));
    } on RadioUnavailable {
      if (mounted) say(tr('Turn on Bluetooth and allow nearby devices, so the cars can hear each other.'));
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (mounted) setState(() => starting = false);
    return v2v.running;
  }

  Future<void> showQr() async {
    if (!await start() || !mounted) return;
    // The sheet has done its job once a car has scanned it.
    int direct() => v2v.cars.where((c) => c.via == null).length;
    final before = direct(), nav = Navigator.of(context);
    var open = true;
    void joined() {
      if (!open || direct() <= before) return;
      open = false;
      nav.pop();
      HapticFeedback.mediumImpact();
      if (mounted) say(tr('Connected.'));
    }

    v2v.addListener(joined);
    await showModalBottomSheet<void>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => const _MyCodeSheet());
    open = false;
    v2v.removeListener(joined);
  }

  Future<void> scanQr() async {
    if (!await start() || !mounted) return;
    // A phone has one camera to give: the plate reader hands it over and takes it back.
    PlateCamera.paused.value = true;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final code = mounted ? await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const V2vCodeScreen())) : null;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    PlateCamera.paused.value = false;
    if (code == null || !mounted || v2v.knows(code)) return;
    await _join(code);
  }

  Future<void> _join(String code) async {
    if (V2vDirect.isDirect(code) != v2v.offline) {
      say(tr('That QR is from another version of the app. End the drive, then scan it.'));
      return;
    }
    if (v2v.offline) say(tr('Connecting…'), const Duration(seconds: 13));
    String msg;
    try {
      msg = await v2v.join(code) ? tr('Connected.')
          : v2v.offline ? tr('Couldn\'t hear the other car. Keep both phones open on this screen, close together, and scan again.') : tr('That code is wrong or has expired. Ask for a new one.');
    } catch (e) {
      debugPrint('v2v join: $e');
      msg = e.toString().contains('convoy_full')
          ? tr('That\'s the limit of 10 connected cars.')
          : e.toString().contains('too_many_attempts')
              ? tr('Too many tries. Please wait an hour.')
              : tr('Something went wrong. Check your internet and try again.');
    }
    if (mounted) say(msg);
  }

  Widget connectButtons() => Row(children: [
        Expanded(child: FilledButton.icon(onPressed: starting ? null : showQr, icon: const Icon(Icons.qr_code_2), label: Text(tr('Show my QR')))),
        const SizedBox(width: 12),
        Expanded(child: OutlinedButton.icon(onPressed: starting ? null : scanQr, icon: const Icon(Icons.qr_code_scanner), label: Text(tr('Scan a QR')))),
      ]);
}

/// The same cars as on the map, as a diagram and a list, with everything that can
/// be set during a drive.
class V2vScreen extends StatefulWidget {
  const V2vScreen({super.key});

  @override
  State<V2vScreen> createState() => _V2vScreenState();
}

class _V2vScreenState extends State<V2vScreen> with V2vActions {
  Widget _note() => FootNote(
      v2v.offline
          ? tr('Bluetooth near, mobile internet far apart. With neither, a car drops out and comes back by itself. It is not a collision warning. Keep your eyes on the road.')
          : tr('This works over mobile internet, so it can be a second or more late, or drop out. It is not a collision warning. Keep your eyes on the road.'),
      icon: Icons.info_outline);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: v2v,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text(tr('Around you')),
          actions: [if (v2v.running) TextButton(onPressed: v2v.stop, child: Text(tr('End drive')))],
        ),
        body: SafeArea(
          child: v2v.running
              ? _live()
              : Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(tr('The drive has ended. Go back to the map to start one.'), textAlign: TextAlign.center, style: DLText.body.copyWith(color: DL.muted)))),
        ),
      ),
    );
  }

  Widget _live() {
    final v = v2v;
    final now = DateTime.now();
    return ListView(padding: const EdgeInsets.fromLTRB(20, 16, 20, 32), children: [
      V2vBanner(v: v),
      const SizedBox(height: 16),
      SectionCard(
        padding: const EdgeInsets.all(8),
        child: AspectRatio(
          aspectRatio: 1.15,
          child: Semantics(label: tr('Map of the cars around you'), child: CustomPaint(painter: RadarPainter(v.me, v.cars, now, you: tr('You')))),
        ),
      ),
      const SizedBox(height: 16),
      if (v.cars.isEmpty) ...[
        Text(tr('No cars connected yet. Show your QR, or scan another driver\'s.'), style: DLText.body.copyWith(color: DL.muted)),
        const SizedBox(height: 12),
      ] else ...[
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (final (i, c) in v.cars.indexed) ...[if (i > 0) const Divider(), _CarRow(c, v, now)],
          ]),
        ),
        const SizedBox(height: 16),
      ],
      if (v.farthest != null) ...[
        Text(tr('Farthest over Bluetooth this drive: {d}', {'d': metresText(v.farthest!)}), style: DLText.small),
        const SizedBox(height: 12),
      ],
      connectButtons(),
      const SizedBox(height: 28),
      Label(tr('Warn the others')),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final h in Hazard.values)
          ChoiceChip(
            label: Text(h == Hazard.accident ? tr('Accident') : tr(h.label)),
            selected: v.hazard == h,
            onSelected: (on) => v.setHazard(on ? h : null),
          ),
      ]),
      const SizedBox(height: 8),
      Text(v.hazard == null ? tr('Tap when stopped, or let a passenger do it.') : tr('Being sent to the cars around you. Tap again to clear.'), style: DLText.small),
      const SizedBox(height: 20),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Let connected cars pass me on')),
        subtitle: Text(tr('Cars connected to them can see you too')),
        value: v.shareOnward,
        onChanged: (on) => v.setShareOnward(on).catchError((Object e) {
          if (mounted) showError(context, e);
        }),
      ),
      const SizedBox(height: 12),
      _note(),
    ]);
  }
}

/// The one line to read at a glance.
class V2vBanner extends StatelessWidget {
  const V2vBanner({super.key, required this.v});
  final V2v v;

  @override
  Widget build(BuildContext context) {
    final w = v.warning;
    final (tone, icon, title, sub) = w != null
        ? (Tone.error, Icons.warning_amber_rounded, warningText(w), [metresText(w.metres), ?w.car.car].join(' · '))
        : v.silent
            ? (Tone.error, Icons.bluetooth_disabled, tr('Other cars can\'t hear you'), tr('Turn on Bluetooth or mobile internet.'))
        : v.lost
            ? (Tone.warning, Icons.cloud_off_outlined, tr('No connection'), tr('Other cars may have moved. Trying again.'))
            : v.me == null
                ? (Tone.info, Icons.gps_not_fixed, tr('Finding your position…'), tr('Works best with a clear view of the sky.'))
                : (Tone.success, Icons.check_circle_outline, v.cars.isEmpty ? tr('Ready to connect') : tr('No warnings from connected cars'), '${(v.me!.speed * 3.6).round()} km/h');
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: tone.bg, borderRadius: BorderRadius.circular(DL.rCard)),
        child: Row(children: [
          Icon(icon, color: tone.fg, size: w != null ? 40 : 28),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: (w != null ? DLText.title : DLText.section).copyWith(color: tone.fg)),
              Text(sub, style: DLText.body.copyWith(color: tone.fg)),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _CarRow extends StatelessWidget {
  const _CarRow(this.c, this.v, this.now);
  final RemoteCar c;
  final V2v v;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final me = v.me;
    final age = c.age(now);
    final via = c.via == null ? null : v.cars.where((x) => x.id == c.via).firstOrNull;
    final where = !c.located || me == null
        ? tr('No recent position')
        : [
            metresText(distanceM(me.lat, me.lng, c.lat!, c.lng!)),
            ?switch (sideOf(me, c)) {
              Side.ahead => tr('ahead'),
              Side.behind => tr('behind'),
              Side.left => tr('left'),
              Side.right => tr('right'),
              null => null,
            },
            if (c.speed != null) '${(c.speed! * 3.6).round()} km/h',
            if (age != null && age.inSeconds >= 5) tr('{n} s ago', {'n': age.inSeconds}),
          ].join(' · ');
    return ListTile(
      leading: IconBadge(c.via == null ? Icons.directions_car : Icons.hub_outlined, size: 40, tone: c.braking || c.hazard != null ? Tone.error : (c.via == null ? Tone.info : null)),
      title: Text(c.car ?? tr('A car'), style: DLText.strong),
      subtitle: Text([
        ?c.plate,
        where,
        if (c.near || c.online) c.near && c.online ? tr('Bluetooth and internet') : c.near ? tr('Bluetooth') : tr('Internet'),
        if (c.braking) tr('Braking hard'),
        if (c.hazard != null) c.hazard == Hazard.accident ? tr('Accident') : tr(c.hazard!.label),
        if (c.via != null) tr('told by {car}', {'car': via?.car ?? tr('A car')}),
      ].join('\n'), style: DLText.small),
      trailing: c.via != null
          ? null
          : IconButton(
              tooltip: tr('Disconnect'),
              icon: const Icon(Icons.link_off, color: DL.muted),
              onPressed: () => v.disconnect(c).catchError((Object e) {
                if (context.mounted) showError(context, e);
              }),
            ),
    );
  }
}

/// My car in the middle, pointing up; the others where they are around it.
class RadarPainter extends CustomPainter {
  RadarPainter(this.me, this.cars, this.now, {required this.you});
  final Fix? me;
  final List<RemoteCar> cars;
  final DateTime now;
  final String you;

  static const _ranges = [100.0, 250.0, 500.0, 1000.0, 2500.0, 5000.0, 20000.0];

  /// Square root, so the cars close by, which matter most, aren't on top of mine.
  static double _scale(double f) => math.sqrt(f.clamp(0, 1));

  void _text(Canvas canvas, String s, Offset at, Color color, {double size = 12, double max = 130}) {
    final p = TextPainter(
      text: TextSpan(text: s, style: DLText.small.copyWith(color: color, fontSize: size, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr, maxLines: 1, ellipsis: '…',
    )..layout(maxWidth: max);
    p.paint(canvas, at - Offset(p.width / 2, 0));
  }

  void _car(Canvas canvas, Offset c, double angle, Color color, double r) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(angle);
    canvas.drawPath(Path()..moveTo(0, -r)..lineTo(r * .75, r)..lineTo(0, r * .55)..lineTo(-r * .75, r)..close(), Paint()..color = color);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final o = size.center(Offset.zero), radius = size.shortestSide / 2 - 14;
    final m = me;
    final placed = m == null ? const <(RemoteCar, double, double)>[] : [
      for (final c in cars)
        if (c.located) (c, distanceM(m.lat, m.lng, c.lat!, c.lng!), bearingDeg(m.lat, m.lng, c.lat!, c.lng!)),
    ];
    final far = placed.fold<double>(0, (x, p) => math.max(x, p.$2));
    final range = _ranges.firstWhere((r) => r >= far, orElse: () => _ranges.last);
    final ring = Paint()..color = DL.lineStrong..style = PaintingStyle.stroke..strokeWidth = 1;
    for (final f in [.5, 1.0]) {
      canvas.drawCircle(o, radius * f, ring);
      _text(canvas, metresText(range * f * f), o + Offset(0, radius * f - 18), DL.muted, size: 11);
    }
    final up = m?.heading ?? 0;
    for (final (c, d, b) in placed) {
      final a = (b - up) * math.pi / 180;
      final at = o + Offset(math.sin(a), -math.cos(a)) * (radius * _scale(d / range));
      final alert = c.braking || c.hazard != null;
      final old = (c.age(now)?.inSeconds ?? 99) >= 5;
      final color = alert ? DL.error : (c.via == null ? DL.violet : DL.muted);
      if (c.via != null) {
        final v = placed.where((p) => p.$1.id == c.via).firstOrNull;
        if (v != null) {
          final va = (v.$3 - up) * math.pi / 180;
          canvas.drawLine(o + Offset(math.sin(va), -math.cos(va)) * (radius * _scale(v.$2 / range)), at, Paint()..color = DL.lineStrong..strokeWidth = 1.5);
        }
      }
      if (alert) canvas.drawCircle(at, 18, Paint()..color = DL.error.withValues(alpha: .15));
      if (c.heading != null) {
        _car(canvas, at, (c.heading! - up) * math.pi / 180, color.withValues(alpha: old ? .4 : 1), 10);
      } else {
        canvas.drawCircle(at, 7, Paint()..color = color.withValues(alpha: old ? .4 : 1));
      }
      if (c.car != null) _text(canvas, c.car!, Offset(at.dx.clamp(66, size.width - 66), math.min(at.dy + 13, size.height - 16)), DL.ink, size: 11);
    }
    _car(canvas, o, 0, DL.ink, 13);
    _text(canvas, you, o + const Offset(0, 15), DL.ink, size: 11);
  }

  @override
  bool shouldRepaint(RadarPainter old) => true;
}

class _MyCodeSheet extends StatelessWidget {
  const _MyCodeSheet();

  @override
  Widget build(BuildContext context) {
    final v = V2v.instance;
    return ListenableBuilder(
      listenable: v,
      builder: (context, _) {
        final code = v.code;
        final live = code != null && (v.codeUntil == null || DateTime.now().isBefore(v.codeUntil!));
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(tr('Let the other driver scan this'), style: DLText.title, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              if (live) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(color: DL.card, borderRadius: BorderRadius.circular(DL.rCard), border: Border.all(color: DL.line)),
                  child: QrImageView(data: Config.v2vUrl(code), size: 230, padding: EdgeInsets.zero),
                ),
                const SizedBox(height: 14),
                Text(code.length == 9 ? '${code[0]} ${code.substring(1, 5)} ${code.substring(5)}' : '${code.substring(0, 4)} ${code.substring(4)}', style: DLText.numeral.copyWith(fontSize: 26, letterSpacing: 3)),
                const SizedBox(height: 6),
                Text(v.codeUntil == null ? tr('Several cars can scan it. Works until you end the drive.') : tr('Several cars can scan it. Works for 10 minutes.'), style: DLText.small, textAlign: TextAlign.center),
              ] else
                FilledButton(
                  onPressed: () => v.newCode().catchError((Object e) {
                    if (context.mounted) showError(context, e);
                  }),
                  child: Text(tr('Make a new code')),
                ),
              const SizedBox(height: 12),
              Text(tr('Connected cars: {n}', {'n': v.cars.where((c) => c.via == null).length}), style: DLText.strong),
            ]),
          ),
        );
      },
    );
  }
}

/// The live camera, looking for another car's QR. It sees a code many times a
/// second; each is handed over at most every few seconds, so holding the phone on
/// a QR that didn't connect tries again.
class QrCamera extends StatefulWidget {
  const QrCamera({super.key, required this.onCode, required this.hint, this.height = 230});
  final double height;
  final ValueChanged<String> onCode;
  final String hint;

  /// Drawn in place of the camera where there is none (tool/v2v_check.dart).
  @visibleForTesting
  static Widget? standIn;

  @override
  State<QrCamera> createState() => _QrCameraState();
}

class _QrCameraState extends State<QrCamera> {
  final _camera = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  final _handled = <String, DateTime>{};
  String? _note;

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  void _detect(BarcodeCapture c) {
    final raw = c.barcodes.firstOrNull?.rawValue;
    if (raw == null || !mounted) return;
    final code = codeFromQr(raw);
    final note = code == null ? tr('That isn\'t a car\'s connect QR.') : null;
    if (note != _note) setState(() => _note = note);
    final now = DateTime.now(), last = _handled[code];
    if (code == null || last != null && now.difference(last) < const Duration(seconds: 4)) return;
    _handled[code] = now;
    widget.onCode(code);
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(DL.rCard),
      child: SizedBox(
        height: widget.height,
        child: Stack(fit: StackFit.expand, children: [
          QrCamera.standIn ??
              MobileScanner(
                controller: _camera,
                onDetect: _detect,
                errorBuilder: (_, _) => ColoredBox(
                  color: DL.ink,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 12, 24, 52),
                      child: InkWell(
                        onTap: () => unawaited(_camera.start().catchError((Object e) => debugPrint('camera: $e'))),
                        child: Text(tr('The camera isn\'t available. Tap to try again, or type the code.'), style: DLText.body.copyWith(color: DL.onDark), textAlign: TextAlign.center),
                      ),
                    ),
                  ),
                ),
              ),
          Center(
            child: Container(
              width: widget.height * .55,
              height: widget.height * .55,
              margin: const EdgeInsets.only(bottom: 36),
              decoration: BoxDecoration(border: Border.all(color: DL.onDark, width: 3), borderRadius: BorderRadius.circular(DL.rSheet)),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              color: DL.ink.withValues(alpha: .78),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Text(_note ?? widget.hint, style: DLText.strong.copyWith(color: DL.onDark), textAlign: TextAlign.center),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Reads another car's QR, or takes its code typed in. Pops with the code.
class V2vCodeScreen extends StatefulWidget {
  const V2vCodeScreen({super.key});

  @override
  State<V2vCodeScreen> createState() => _V2vCodeScreenState();
}

class _V2vCodeScreenState extends State<V2vCodeScreen> {
  final _typed = TextEditingController();
  bool _done = false;
  String? _error;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  void _use(String raw) {
    if (_done) return;
    final code = codeFromQr(raw);
    if (code == null) {
      setState(() => _error = tr('That code isn\'t complete. Type all of it.'));
      return;
    }
    _done = true;
    Navigator.of(context).pop(code);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Scan a QR'))),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
          Text(tr('On the other phone, tap Show my QR.'), style: DLText.body.copyWith(color: DL.muted)),
          const SizedBox(height: 16),
          QrCamera(onCode: _use, hint: tr('Point at the other car\'s QR')),
          const SizedBox(height: 20),
          FieldLabel(tr('Or type the code under it')),
          TextField(
            controller: _typed,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            maxLength: 11,
            decoration: InputDecoration(hintText: V2v.instance.offline ? 'D ABCD EFGH' : 'ABCD EFGH', counterText: '', errorText: _error),
            onSubmitted: (s) => _use(s),
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => _use(_typed.text), child: Text(tr('Connect'))),
        ]),
      ),
    );
  }
}

/// Home's way in; shows the live state while a drive is on.
class V2vCard extends StatelessWidget {
  const V2vCard({super.key});

  @override
  Widget build(BuildContext context) {
    final v = V2v.instance;
    return ListenableBuilder(
      listenable: v,
      builder: (context, _) {
        final w = v.warning;
        return Material(
          color: w != null ? DL.error : DL.ink,
          borderRadius: BorderRadius.circular(DL.rCard),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => push(context, const DriveScreen()),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Label(tr('Car to car'), color: DL.onDarkMuted),
                    const SizedBox(height: 8),
                    Text(
                        w != null
                            ? '${warningText(w)} · ${metresText(w.metres)}'
                            : v.running
                                ? tr('Connected cars: {n}', {'n': v.cars.where((c) => c.via == null).length})
                                : tr('Connect with another car'),
                        style: DLText.section.copyWith(color: DL.onDark, fontSize: 22, height: 1.2)),
                    const SizedBox(height: 8),
                    Text(
                        v.running
                            ? tr('Your position is being shared. Tap to open.')
                            : tr('Scan each other\'s QR, then see where the other car is, when it brakes, and what it knows about the road ahead.'),
                        style: DLText.body.copyWith(color: DL.onDarkMuted, height: 1.45)),
                  ]),
                ),
                const SizedBox(width: 16),
                Icon(v.running ? Icons.sensors : Icons.qr_code_scanner, color: DL.onDark, size: 36),
              ]),
            ),
          ),
        );
      },
    );
  }
}
