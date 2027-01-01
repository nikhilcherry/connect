import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../l10n.dart';
import '../services/v2v_logic.dart';
import '../theme.dart';

/// The map on the main page: me and the cars around me, where they really are.
///
/// The streets are made up, so it needs no internet and no map service: the
/// stand-in for google_drive_map.dart, which takes the same things.
class DriveMap extends StatefulWidget {
  const DriveMap({super.key, required this.me, required this.cars, required this.you, this.padding = EdgeInsets.zero, this.onCar});
  final Fix? me;
  final List<RemoteCar> cars;
  final String you;

  /// Parts of the map covered by other things; my car is centred in what's left.
  final EdgeInsets padding;
  final ValueChanged<RemoteCar>? onCar;

  @override
  State<DriveMap> createState() => DriveMapState();
}

/// A car being drawn: glides between the positions that arrive about once a second.
class _Mover {
  _Mover(this.at, this.heading);
  Offset at; // metres east, south
  double? heading;
  final trail = <Offset>[];
}

/// What the buttons beside the map can do, whichever map it is.
abstract interface class DriveMapControl {
  void recentre();
  void zoom(double by);
}

class DriveMapState extends State<DriveMap> with SingleTickerProviderStateMixin implements DriveMapControl {
  late final Ticker _ticker = createTicker(_frame);
  final _repaint = ValueNotifier<int>(0);
  (double, double)? _origin; // where the made-up streets start: my first position
  _Mover? _me;
  final _others = <String, _Mover>{};
  double _scale = 1.2; // pixels per metre
  Offset _centre = Offset.zero;
  bool _following = true;
  double _startScale = 1;
  final _steady = SteadyZoom();
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  void recentre() => setState(() => _following = true);

  @override
  void zoom(double by) => setState(() {
        _following = false;
        _scale = (_scale * by).clamp(.02, 6);
      });

  Offset _metres(double lat, double lng) {
    final o = _origin!;
    return Offset((lng - o.$2) * 111194.9 * math.cos(o.$1 * math.pi / 180), (o.$1 - lat) * 111194.9);
  }

  /// Where a car is by now: its last position, moved on at the speed it had.
  Offset _now(double lat, double lng, double? speed, double? heading, Duration age) {
    final p = _metres(lat, lng);
    if (speed == null || heading == null || speed < 1) return p;
    final d = speed * (age.inMilliseconds / 1000).clamp(0, 3), h = heading * math.pi / 180;
    return p + Offset(math.sin(h), -math.cos(h)) * d;
  }

  void _frame(Duration t) {
    final dt = ((t - _last).inMicroseconds / 1e6).clamp(0.0, .1);
    if ((t - _last).inMilliseconds < 30) return; // 30 a second is plenty, and cooler
    _last = t;
    final now = DateTime.now(), m = widget.me;
    if (m != null) _origin ??= (m.lat, m.lng);
    if (_origin == null) {
      final c = widget.cars.where((c) => c.located).firstOrNull;
      if (c != null) _origin = (c.lat!, c.lng!);
    }
    void glide(_Mover v, Offset to, double? heading) {
      final far = (to - v.at).distance;
      v.at = far > 400 ? to : v.at + (to - v.at) * (1 - math.exp(-dt * 4));
      if (heading != null) {
        final from = v.heading ?? heading;
        v.heading = from + angleBetween(from, heading) * (1 - math.exp(-dt * 5));
      }
      if (far > 400) v.trail.clear();
      if (v.trail.isEmpty || (v.trail.last - v.at).distance > 6) {
        v.trail.add(v.at);
        if (v.trail.length > 160) v.trail.removeAt(0);
      }
    }

    if (_origin != null) {
      if (m != null) {
        final to = _now(m.lat, m.lng, m.speed, m.heading, now.difference(m.at));
        glide(_me ??= _Mover(to, m.heading), to, m.heading);
      }
      final seen = <String>{};
      for (final c in widget.cars) {
        if (!c.located) continue;
        seen.add(c.id);
        final e = estimate(c, now), to = _metres(e.lat, e.lng);
        glide(_others.putIfAbsent(c.id, () => _Mover(to, c.heading)), to, c.heading);
      }
      _others.removeWhere((id, _) => !seen.contains(id));
    }
    if (_following) {
      final me = _me?.at ?? _others.values.firstOrNull?.at ?? Offset.zero;
      // Zoomed so that the cars fit, up to a couple of kilometres.
      final far = _others.values.fold<double>(90, (x, o) => math.max(x, (o.at - me).distance)).clamp(90.0, 2500.0);
      final box = context.size;
      if (box != null) {
        final room = math.min(box.width - 90, box.height - widget.padding.vertical - 120) / 2;
        final level = _steady.next(math.log((math.max(room, 60) / far).clamp(.02, 1.9)) / math.ln2, now), want = math.pow(2, level).toDouble();
        _scale *= math.exp(math.log(want / _scale) * (1 - math.exp(-dt * 2.5)));
      }
      _centre += (me - _centre) * ((me - _centre).distance > 500 ? 1 : (1 - math.exp(-dt * 6)));
    }
    _repaint.value++;
  }

  Offset _middle(Size s) => Offset(s.width / 2, widget.padding.top + (s.height - widget.padding.vertical) / 2);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onScaleStart: (d) {
        _startScale = _scale;
        setState(() => _following = false);
      },
      onScaleUpdate: (d) {
        _scale = (_startScale * d.scale).clamp(.02, 6);
        _centre -= d.focalPointDelta / _scale;
      },
      onTapUp: (d) {
        final mid = _middle(context.size!);
        for (final c in widget.cars) {
          final o = _others[c.id];
          if (o != null && (mid + (o.at - _centre) * _scale - d.localPosition).distance < 44) return widget.onCar?.call(c);
        }
      },
      child: RepaintBoundary(child: CustomPaint(size: Size.infinite, painter: _MapPainter(this))),
    );
  }
}

class _MapPainter extends CustomPainter {
  _MapPainter(this.s) : super(repaint: s._repaint);
  final DriveMapState s;

  static const _land = Color(0xFFF2F3F0), _block = Color(0xFFE9EAE6), _building = Color(0xFFDDDFDC), _park = Color(0xFFCDE8CB), _water = Color(0xFFA9D7EE);
  static const _road = Color(0xFFFFFFFF), _edge = Color(0xFFD3D7DB), _highway = Color(0xFFFCD976), _highwayEdge = Color(0xFFE9B949), _name = Color(0xFF7A8088);

  /// Main roads every this many metres, small ones in between.
  static const _big = 480.0, _small = 120.0;

  static int _hash(int a, int b, int c) {
    var h = (a * 73856093) ^ (b * 19349663) ^ (c * 83492791);
    h = (h ^ (h >> 13)) * 1274126177;
    return (h ^ (h >> 16)) & 0x7fffffff;
  }

  /// Main roads aren't quite straight.
  static double _bend(double along, int road) => 14 * math.sin(along / 260 + road * 1.7) + 6 * math.sin(along / 97 + road);

  void _text(Canvas canvas, String t, Offset at, {double size = 11, Color color = _name, double angle = 0, FontWeight weight = FontWeight.w600, bool halo = true}) {
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.rotate(angle);
    for (final edge in [if (halo) true, false]) {
      final style = TextStyle(
        fontFamily: 'Manrope', fontSize: size, fontWeight: weight, color: edge ? null : color,
        foreground: edge ? (Paint()..style = PaintingStyle.stroke..strokeWidth = 3..color = Colors.white) : null,
      );
      final p = TextPainter(text: TextSpan(text: t, style: style), textDirection: TextDirection.ltr, maxLines: 1)..layout();
      p.paint(canvas, Offset(-p.width / 2, -p.height / 2));
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.drawColor(_land, BlendMode.src);
    final k = s._scale, mid = s._middle(size), c = s._centre;
    Offset at(double x, double y) => mid + (Offset(x, y) - c) * k;
    final x0 = c.dx - mid.dx / k, x1 = c.dx + (size.width - mid.dx) / k;
    final y0 = c.dy - mid.dy / k, y1 = c.dy + (size.height - mid.dy) / k;
    final fill = Paint();

    // Blocks: parks, a lake here and there, and buildings when close enough.
    if (k > .06) {
      for (var i = (x0 / _big).floor(); i <= (x1 / _big).floor(); i++) {
        for (var j = (y0 / _big).floor(); j <= (y1 / _big).floor(); j++) {
          final h = _hash(i, j, 1), r = Rect.fromPoints(at(i * _big, j * _big), at((i + 1) * _big, (j + 1) * _big));
          final green = h % 5 == 0 && (i != 0 || j != 0), lake = !green && h % 11 == 3 && (i.abs() > 1 || j.abs() > 1);
          canvas.drawRect(r, fill..color = _block);
          if (green) {
            canvas.drawRRect(RRect.fromRectAndRadius(r.deflate(_small * k * .5), Radius.circular(30 * k)), fill..color = _park);
          } else if (lake) {
            canvas.drawOval(r.deflate(_small * k * .7), fill..color = _water);
          } else if (k > .35) {
            for (var a = 0; a < 4; a++) {
              for (var b = 0; b < 4; b++) {
                for (var n = 0; n < 4; n++) {
                  final q = _hash(i * 16 + a, j * 16 + b, n + 7);
                  if (q % 7 == 0) continue;
                  final bx = i * _big + a * _small + 14 + (n % 2) * 50, by = j * _big + b * _small + 14 + (n ~/ 2) * 50;
                  final w = 26.0 + q % 17, d = 24.0 + (q >> 5) % 19;
                  final o = at(bx, by);
                  if (o.dx > size.width || o.dy > size.height || o.dx + w * k < 0 || o.dy + d * k < 0) continue;
                  canvas.drawRRect(RRect.fromRectAndRadius(o & Size(w * k, d * k), Radius.circular(2 * k)), fill..color = _building);
                }
              }
            }
          }
        }
      }
    }

    void line(Path p, double metres, Color edge, Color inside, {double least = 2}) {
      final w = math.max(least, metres * k);
      canvas.drawPath(p, Paint()..style = PaintingStyle.stroke..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round..strokeWidth = w + 2..color = edge);
      canvas.drawPath(p, Paint()..style = PaintingStyle.stroke..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round..strokeWidth = w..color = inside);
    }

    // Small streets.
    if (k > .16) {
      final p = Path();
      for (var i = (x0 / _small).floor(); i <= (x1 / _small).ceil(); i++) {
        if (i % 4 == 0) continue;
        for (var j = (y0 / _big).floor(); j <= (y1 / _big).floor(); j++) {
          final h = _hash((i / 4).floor(), j, 1);
          if (h % 5 == 0 || h % 11 == 3 || _hash(i, j, 3) % 6 == 0) continue;
          final a = at(i * _small, j * _big), b = at(i * _small, (j + 1) * _big);
          p..moveTo(a.dx, a.dy)..lineTo(b.dx, b.dy);
        }
      }
      for (var j = (y0 / _small).floor(); j <= (y1 / _small).ceil(); j++) {
        if (j % 4 == 0) continue;
        for (var i = (x0 / _big).floor(); i <= (x1 / _big).floor(); i++) {
          final h = _hash(i, (j / 4).floor(), 1);
          if (h % 5 == 0 || h % 11 == 3 || _hash(i, j, 4) % 6 == 0) continue;
          final a = at(i * _big, j * _small), b = at((i + 1) * _big, j * _small);
          p..moveTo(a.dx, a.dy)..lineTo(b.dx, b.dy);
        }
      }
      line(p, 7, _edge, _road, least: 1.5);
    }

    // Main roads; every fifth one is a highway.
    final step = math.max(30.0, 14 / k);
    for (final high in [false, true]) {
      final p = Path();
      for (var i = (x0 / _big).floor(); i <= (x1 / _big).ceil(); i++) {
        if ((i % 5 == 2) != high) continue;
        if (!high && k < .05) continue;
        var first = true;
        for (var y = (y0 / step).floor() * step; y <= y1 + step; y += step) {
          final o = at(i * _big + (i == 0 ? 0 : _bend(y, i)), y);
          first ? p.moveTo(o.dx, o.dy) : p.lineTo(o.dx, o.dy);
          first = false;
        }
      }
      for (var j = (y0 / _big).floor(); j <= (y1 / _big).ceil(); j++) {
        if ((j % 5 == 3) != high) continue;
        if (!high && k < .05) continue;
        var first = true;
        for (var x = (x0 / step).floor() * step; x <= x1 + step; x += step) {
          final o = at(x, j * _big + (j == 0 ? 0 : _bend(x, j + 50)));
          first ? p.moveTo(o.dx, o.dy) : p.lineTo(o.dx, o.dy);
          first = false;
        }
      }
      high ? line(p, 22, _highwayEdge, _highway, least: 3.5) : line(p, 15, _edge, _road, least: 2.5);
    }

    // The road each moving car is on: where it has been, and on ahead.
    for (final v in [...s._others.values, ?s._me]) {
      if (v.trail.length < 3 || v.heading == null) continue;
      final p = Path(), a = at(v.trail.first.dx, v.trail.first.dy);
      p.moveTo(a.dx, a.dy);
      for (final q in v.trail.skip(1)) {
        final o = at(q.dx, q.dy);
        p.lineTo(o.dx, o.dy);
      }
      final h = v.heading! * math.pi / 180, on = v.at + Offset(math.sin(h), -math.cos(h)) * 700, o = at(on.dx, on.dy);
      p.lineTo(o.dx, o.dy);
      line(p, 16, _edge, _road, least: 4);
    }

    // Street names.
    if (k > .28) {
      String nth(int n) => '$n${n % 100 ~/ 10 == 1 ? 'th' : const {1: 'st', 2: 'nd', 3: 'rd'}[n % 10] ?? 'th'}';
      for (var i = (x0 / _big).floor(); i <= (x1 / _big).ceil(); i++) {
        for (var j = (y0 / _big).floor(); j <= (y1 / _big).ceil(); j++) {
          _text(canvas, '${nth(i.abs() + 1)} Main Road', at(i * _big + (i == 0 ? 0 : _bend((j + .3) * _big, i)), (j + .3) * _big), angle: -math.pi / 2);
          _text(canvas, '${nth(j.abs() + 1)} Cross', at((i + .65) * _big, j * _big + (j == 0 ? 0 : _bend((i + .65) * _big, j + 50))));
        }
      }
    }

    // The cars.
    final now = DateTime.now(), inner = (Offset.zero & size).deflate(26);
    final area = Rect.fromLTRB(inner.left, inner.top + s.widget.padding.top, inner.right, inner.bottom - s.widget.padding.bottom);
    for (final car in s.widget.cars) {
      final v = s._others[car.id];
      if (v == null) continue;
      final o = at(v.at.dx, v.at.dy), alert = car.braking || car.hazard != null, color = CarArt.colour(car, now);
      if (area.contains(o)) {
        CarArt.pin(canvas, o, v.heading, color, alert);
      } else {
        // Outside the picture: an arrow at the edge, pointing to it.
        final from = area.center, dir = o - from;
        final t = math.min((area.width / 2) / math.max(dir.dx.abs(), .01), (area.height / 2) / math.max(dir.dy.abs(), .01));
        final e = from + dir * t;
        canvas.drawCircle(e, 15, Paint()..color = Colors.white);
        CarArt.arrow(canvas, e, math.atan2(dir.dx, -dir.dy), color, 9);
      }
      final me = s._me;
      final away = me == null ? null : (v.at - me.at).distance;
      _tag(canvas, size, area.contains(o) ? o : Offset(o.dx.clamp(area.left, area.right), o.dy.clamp(area.top, area.bottom)), car, away, color);
    }
    final me = s._me, fix = s.widget.me;
    if (me != null) {
      final o = at(me.at.dx, me.at.dy);
      final r = (fix?.accuracy ?? 0) * k;
      if (r > 16 && r < size.width) canvas.drawCircle(o, r, Paint()..color = const Color(0x224285F4));
      CarArt.me(canvas, o, me.heading);
      _text(canvas, s.widget.you, o + const Offset(0, 22), size: 12, color: DL.ink, weight: FontWeight.w700);
    }
  }

  /// Name, distance and speed on a white label above the car.
  void _tag(Canvas canvas, Size size, Offset o, RemoteCar car, double? away, Color color) {
    final p = CarArt.label(car, away), w = p.width + 18, h = p.height + 10;
    final above = o.dy - 24 - h > s.widget.padding.top;
    CarArt.tag(canvas, Offset((o.dx - w / 2).clamp(6, math.max(6, size.width - w - 6)), above ? o.dy - 24 - h : o.dy + 24), p, color);
  }

  @override
  bool shouldRepaint(_MapPainter old) => true;
}

/// How cars look on either map.
class CarArt {
  static Color colour(RemoteCar c, DateTime now) =>
      (c.braking || c.hazard != null ? DL.error : c.via == null ? DL.violet : DL.muted).withValues(alpha: (c.age(now) ?? const Duration(days: 1)) >= guessAfter ? .55 : 1);

  static void arrow(Canvas canvas, Offset o, double angle, Color color, double r) {
    canvas.save();
    canvas.translate(o.dx, o.dy);
    canvas.rotate(angle);
    canvas.drawPath(Path()..moveTo(0, -r)..lineTo(r * .8, r)..lineTo(0, r * .55)..lineTo(-r * .8, r)..close(), Paint()..color = color);
    canvas.restore();
  }

  static void pin(Canvas canvas, Offset o, double? heading, Color color, bool alert) {
    if (alert) {
      final t = (DateTime.now().millisecondsSinceEpoch % 1200) / 1200;
      canvas.drawCircle(o, 16 + 26 * t, Paint()..color = DL.error.withValues(alpha: .35 * (1 - t)));
    }
    canvas.drawCircle(o + const Offset(0, 1), 17, Paint()..color = const Color(0x40000000)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
    canvas.drawCircle(o, 16, Paint()..color = Colors.white);
    canvas.drawCircle(o, 13.5, Paint()..color = color);
    if (heading != null) {
      arrow(canvas, o, heading * math.pi / 180, Colors.white, 7.5);
    } else {
      final i = TextPainter(
        text: TextSpan(text: String.fromCharCode(Icons.directions_car.codePoint), style: TextStyle(fontFamily: Icons.directions_car.fontFamily, fontSize: 17, color: Colors.white)),
        textDirection: TextDirection.ltr,
      )..layout();
      i.paint(canvas, o - Offset(i.width / 2, i.height / 2));
    }
  }

  static List<String> words(RemoteCar car, double? away) {
    final age = car.age(DateTime.now()) ?? Duration.zero, guess = age >= guessAfter;
    return [
      car.car ?? car.plate ?? '…',
      [
        ?car.car == null ? null : car.plate,
        if (away != null) '${guess ? '≈ ' : ''}${metres(away)}',
        if (guess) tr('{n} s ago', {'n': age.inSeconds ~/ 5 * 5}) else if ((car.speed ?? 0) >= 1) '${(car.speed! * 3.6).round()} km/h',
      ].join('  '),
    ];
  }

  static TextPainter label(RemoteCar car, double? away) {
    final [name, rest] = words(car, away);
    return TextPainter(
      text: TextSpan(style: const TextStyle(fontFamily: 'Manrope', fontSize: 12.5, fontWeight: FontWeight.w700, color: DL.ink), children: [
        TextSpan(text: name),
        TextSpan(text: '\n$rest', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: DL.muted)),
      ]),
      textDirection: TextDirection.ltr, textAlign: TextAlign.center, maxLines: 2, ellipsis: '…',
    )..layout(maxWidth: 220);
  }

  static void tag(Canvas canvas, Offset at, TextPainter p, Color color) {
    final box = RRect.fromRectAndRadius(at & Size(p.width + 18, p.height + 10), const Radius.circular(9));
    canvas.drawRRect(box.shift(const Offset(0, 1)), Paint()..color = const Color(0x33000000)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
    canvas.drawRRect(box, Paint()..color = Colors.white);
    canvas.drawRRect(box, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.2..color = color.withValues(alpha: .6));
    p.paint(canvas, at + const Offset(9, 5));
  }

  static void me(Canvas canvas, Offset o, double? heading) {
    if (heading != null) {
      final a = heading * math.pi / 180;
      final cone = Path()..moveTo(o.dx, o.dy)..arcTo(Rect.fromCircle(center: o, radius: 46), a - math.pi / 2 - .45, .9, false)..close();
      canvas.drawPath(cone, Paint()..shader = ui.Gradient.radial(o, 46, const [Color(0x994285F4), Color(0x004285F4)]));
    }
    canvas.drawCircle(o, 13, Paint()..color = const Color(0x40000000)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
    canvas.drawCircle(o, 12, Paint()..color = Colors.white);
    canvas.drawCircle(o, 8.5, Paint()..color = const Color(0xFF4285F4));
  }

  static String metres(double m) => m >= 950 ? '${(m / 1000).toStringAsFixed(1)} km' : '${m < 20 ? m.round() : (m / 10).round() * 10} m';
}
