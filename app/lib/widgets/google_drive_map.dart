import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../services/v2v_logic.dart';
import 'drive_map.dart';

/// The cars around me on Google Maps. Needs internet for the streets; the cars
/// themselves are drawn either way.
class GoogleDriveMap extends StatefulWidget {
  const GoogleDriveMap({super.key, required this.me, required this.cars, this.padding = EdgeInsets.zero, this.onCar});
  final Fix? me;
  final List<RemoteCar> cars;
  final EdgeInsets padding;
  final ValueChanged<RemoteCar>? onCar;

  @override
  State<GoogleDriveMap> createState() => _GoogleDriveMapState();
}

class _Spot {
  _Spot(this.lat, this.lng, this.heading);
  double lat, lng;
  double? heading;
}

class _GoogleDriveMapState extends State<GoogleDriveMap> implements DriveMapControl {
  static const _tick = Duration(milliseconds: 100);
  GoogleMapController? _map;
  Timer? _timer;
  _Spot? _me;
  final _others = <String, _Spot>{};
  final _art = <String, BitmapDescriptor>{}, _drawing = <String>{};
  Set<Marker> _markers = const {};
  bool _following = true;
  int _n = 0;
  double _zoom = 16;
  final _steady = SteadyZoom();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(_tick, (_) => _step());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  void recentre() {
    _following = true;
    _follow();
  }

  @override
  void zoom(double by) {
    _following = false;
    unawaited(_map?.animateCamera(CameraUpdate.zoomBy(by > 1 ? 1 : -1)));
  }

  /// A picture for a marker, drawn once and kept. Null until it is ready.
  BitmapDescriptor? _picture(String key, Size size, void Function(Canvas) draw) {
    final have = _art[key];
    if (have != null || !_drawing.add(key)) return have;
    unawaited(() async {
      final ratio = MediaQuery.devicePixelRatioOf(context), rec = ui.PictureRecorder(), canvas = Canvas(rec)..scale(ratio);
      draw(canvas);
      final img = await rec.endRecording().toImage((size.width * ratio).ceil(), (size.height * ratio).ceil());
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (_art.length > 160) _art.clear(); // labels change with every ten metres
      _art[key] = BitmapDescriptor.bytes(png!.buffer.asUint8List(), imagePixelRatio: ratio);
      _drawing.remove(key);
    }());
    return null;
  }

  void _glide(_Spot s, double la, double ln, double? heading) {
    final off = distanceM(s.lat, s.lng, la, ln);
    // Small steps look smooth; a bigger correction after a lost signal is spread
    // over a second or two, so the car drives back into place.
    final k = off > 600 ? 1.0 : off > 25 ? .12 : .33;
    s
      ..lat += (la - s.lat) * k
      ..lng += (ln - s.lng) * k;
    if (heading != null) s.heading = (s.heading ?? heading) + angleBetween(s.heading ?? heading, heading) * .4;
  }

  final _lastLabel = <String, BitmapDescriptor>{};

  void _step() {
    if (!mounted) return;
    final now = DateTime.now(), m = widget.me, out = <Marker>{};
    if (m != null) _glide(_me ??= _Spot(m.lat, m.lng, m.heading), m.lat, m.lng, m.heading);
    final seen = <String>{};
    for (final c in widget.cars) {
      if (!c.located) continue;
      seen.add(c.id);
      final e = estimate(c, now), s = _others.putIfAbsent(c.id, () => _Spot(e.lat, e.lng, c.heading));
      _glide(s, e.lat, e.lng, c.heading);
      final colour = CarArt.colour(c, now), at = LatLng(s.lat, s.lng);
      // Turned by the map, so one picture does for every direction.
      final pin = _picture('pin ${colour.toARGB32()} ${s.heading != null}', const Size(48, 48), (k) => CarArt.pin(k, const Offset(24, 24), s.heading == null ? null : 0, colour, false));
      if (pin != null) {
        out.add(Marker(markerId: MarkerId(c.id), position: at, icon: pin, anchor: const Offset(.5, .5), rotation: s.heading ?? 0, zIndexInt: 2, onTap: () => widget.onCar?.call(c), consumeTapEvents: true));
      }
      final away = _me == null ? null : distanceM(_me!.lat, _me!.lng, s.lat, s.lng);
      final text = CarArt.label(c, away), size = Size(text.width + 26, text.height + 42);
      final label = _picture('tag ${CarArt.words(c, away)} ${colour.toARGB32()}', size, (k) => CarArt.tag(k, const Offset(4, 4), text, colour)) ?? _lastLabel[c.id];
      if (label != null) {
        _lastLabel[c.id] = label;
        out.add(Marker(markerId: MarkerId('${c.id} tag'), position: at, icon: label, anchor: const Offset(.5, 1), zIndexInt: 3, onTap: () => widget.onCar?.call(c), consumeTapEvents: true));
      }
    }
    _others.removeWhere((id, _) => !seen.contains(id));
    _lastLabel.removeWhere((id, _) => !seen.contains(id));
    final me = _me;
    if (me != null) {
      final dot = _picture('me ${me.heading != null}', const Size(100, 100), (k) => CarArt.me(k, const Offset(50, 50), me.heading == null ? null : 0));
      if (dot != null) out.add(Marker(markerId: const MarkerId('me'), position: LatLng(me.lat, me.lng), icon: dot, anchor: const Offset(.5, .5), rotation: me.heading ?? 0, flat: true, zIndexInt: 1));
    }
    setState(() => _markers = out);
    if (_n++ % 10 == 0) _follow();
  }

  /// Keeps my car in the middle, zoomed so that the others fit, up to a couple of kilometres.
  void _follow() {
    final me = _me ?? _others.values.firstOrNull, box = context.size;
    if (!_following || _map == null || me == null || box == null) return;
    final far = _others.values.fold<double>(90, (x, o) => math.max(x, distanceM(me.lat, me.lng, o.lat, o.lng))).clamp(90.0, 2500.0);
    final room = math.max(60.0, math.min(box.width - 90, box.height - widget.padding.vertical - 120) / 2);
    final want = (math.log(156543.03 * math.cos(me.lat * math.pi / 180) * room / far) / math.ln2).clamp(11.0, 18.0);
    _zoom = _steady.next(want, DateTime.now());
    unawaited(_map!.animateCamera(CameraUpdate.newCameraPosition(CameraPosition(target: LatLng(me.lat, me.lng), zoom: _zoom))));
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.me;
    return Listener(
      onPointerDown: (_) => _following = false, // a hand on the map: leave it where they put it
      child: GoogleMap(
        initialCameraPosition: CameraPosition(target: LatLng(m?.lat ?? 12.9716, m?.lng ?? 77.5946), zoom: m == null ? 12 : 16),
        onMapCreated: (c) {
          _map = c;
          _follow();
        },
        markers: _markers,
        circles: {
          if (m != null && m.accuracy > 15 && m.accuracy < 200)
            Circle(circleId: const CircleId('accuracy'), center: LatLng(_me?.lat ?? m.lat, _me?.lng ?? m.lng), radius: m.accuracy, strokeWidth: 0, fillColor: const Color(0x224285F4)),
        },
        padding: widget.padding,
        trafficEnabled: true,
        zoomControlsEnabled: false, mapToolbarEnabled: false, compassEnabled: false, myLocationButtonEnabled: false,
        rotateGesturesEnabled: false, tiltGesturesEnabled: false,
      ),
    );
  }
}
