import 'dart:math' as math;

/// Vehicle-to-vehicle reasoning: plain logic, tested without GPS or a server.

enum Hazard {
  breakdown('breakdown', /*t*/'Breakdown'),
  accident('accident', /*t*/'Accident ahead'),
  blocked('blocked', /*t*/'Road blocked'),
  slippery('slippery', /*t*/'Slippery road');

  const Hazard(this.wire, this.label);
  final String wire;
  final String label;
  static Hazard? parse(Object? s) => values.where((h) => h.wire == s).firstOrNull;
}

/// My own car, from the phone's GPS.
class Fix {
  const Fix({required this.lat, required this.lng, required this.accuracy, required this.speed, this.heading, required this.at});
  final double lat, lng, accuracy, speed;

  /// Degrees from north. Null when too slow for GPS to know.
  final double? heading;
  final DateTime at;
}

/// Another car, as the server passed it on.
class RemoteCar {
  const RemoteCar({required this.id, this.car, this.plate, this.via, this.lat, this.lng, this.accuracy, this.speed, this.heading, this.braking = false, this.hazard, this.ageMs, required this.receivedAt, this.near = false, this.online = false});
  final String id;
  final String? car;

  /// The number plate my camera read to connect to it.
  final String? plate;

  /// The connected car that told us about this one; null when connected directly.
  final String? via;
  final double? lat, lng, accuracy, speed, heading;
  final bool braking;
  final Hazard? hazard;
  final int? ageMs;
  final DateTime receivedAt;

  /// Heard in the last seconds over Bluetooth, and over the internet.
  final bool near, online;

  bool get located => lat != null && lng != null;

  /// How old the position is by now.
  Duration? age(DateTime now) => ageMs == null ? null : now.difference(receivedAt) + Duration(milliseconds: ageMs!);

  factory RemoteCar.fromJson(Map<String, dynamic> j, DateTime now) {
    double? d(String k) => (j[k] as num?)?.toDouble();
    return RemoteCar(
      id: j['id'] as String, car: j['car'] as String?, via: j['via'] as String?, lat: d('lat'), lng: d('lng'), accuracy: d('accuracy_m'),
      speed: d('speed_mps'), heading: d('heading'), braking: j['braking'] == true, hazard: Hazard.parse(j['hazard']),
      ageMs: (j['age_ms'] as num?)?.toInt(), receivedAt: now,
    );
  }
}

double _rad(double d) => d * math.pi / 180;

/// Metres between two points. Flat-earth, good to centimetres at these ranges.
double distanceM(double lat1, double lng1, double lat2, double lng2) {
  final x = _rad(lng2 - lng1) * math.cos(_rad((lat1 + lat2) / 2)), y = _rad(lat2 - lat1);
  return math.sqrt(x * x + y * y) * 6371000;
}

/// Degrees from north, 0..360.
double bearingDeg(double lat1, double lng1, double lat2, double lng2) {
  final x = _rad(lng2 - lng1) * math.cos(_rad((lat1 + lat2) / 2)), y = _rad(lat2 - lat1);
  return (math.atan2(x, y) * 180 / math.pi + 360) % 360;
}

/// Smallest signed turn from [a] to [b], -180..180.
double angleBetween(double a, double b) => (b - a + 540) % 360 - 180;

/// Where a car probably is by now. A signal that drops out for a moment must not
/// make it vanish: it carries on the way it was going, less and less surely, and
/// so comes to rest after a while instead of driving off the map. Only for
/// showing: warnings are never raised on a guess.
({double lat, double lng}) estimate(RemoteCar c, DateTime now) {
  final v = c.speed ?? 0, h = c.heading;
  if (h == null || v < 1) return (lat: c.lat!, lng: c.lng!);
  const trust = 12.0; // seconds
  final s = (c.age(now)?.inMilliseconds ?? 0) / 1000, d = v * trust * (1 - math.exp(-s / trust));
  return (lat: c.lat! + d * math.cos(_rad(h)) / 111194.9, lng: c.lng! + d * math.sin(_rad(h)) / (111194.9 * math.cos(_rad(c.lat!))));
}

/// Older than this, a position on the map is a guess and is drawn as one.
const guessAfter = Duration(seconds: 6);

/// How far the map is zoomed: out as soon as a car needs it, in only once it has
/// been too wide for a while, so it doesn't breathe with every hiccup.
class SteadyZoom {
  double? _at;
  DateTime? _since;

  /// [want] in map zoom levels (one more is twice as close).
  double next(double want, DateTime now) {
    final at = _at;
    if (at == null || want < at - .15) {
      _since = null;
      return _at = want;
    }
    if (want < at + .8) {
      _since = null;
      return at;
    }
    final since = _since ??= now;
    if (now.difference(since) < const Duration(seconds: 10)) return at;
    _since = null;
    return _at = want;
  }
}

enum Side { ahead, behind, left, right }

/// Where [c] is as seen from my driver's seat; null until I'm moving.
Side? sideOf(Fix me, RemoteCar c) {
  if (me.heading == null || !c.located) return null;
  final r = angleBetween(me.heading!, bearingDeg(me.lat, me.lng, c.lat!, c.lng!));
  if (r.abs() <= 45) return Side.ahead;
  if (r.abs() >= 135) return Side.behind;
  return r < 0 ? Side.left : Side.right;
}

enum WarningKind { braking, stopped, hazard }

class V2vWarning {
  const V2vWarning(this.kind, this.car, this.metres);
  final WarningKind kind;
  final RemoteCar car;
  final double metres;

  /// The same event keeps its key, so the phone buzzes once and not every second.
  String get key => '${kind.name}:${car.id}:${car.hazard?.wire ?? ''}';
}

const _fresh = Duration(seconds: 4);

/// The one thing worth interrupting the driver for, or null. Only cars ahead of
/// a moving car count, with a recent and reasonably exact position on both sides:
/// a false alarm teaches people to ignore the next one.
V2vWarning? worstWarning(Fix? me, List<RemoteCar> cars, DateTime now) {
  if (me == null || me.heading == null || me.speed < 3 || me.accuracy > 30 || now.difference(me.at) > _fresh) return null;
  final found = <V2vWarning>[];
  for (final c in cars) {
    final age = c.age(now);
    if (!c.located || age == null || (c.accuracy ?? 99) > 30) continue;
    final m = distanceM(me.lat, me.lng, c.lat!, c.lng!);
    final off = angleBetween(me.heading!, bearingDeg(me.lat, me.lng, c.lat!, c.lng!)).abs();
    if (off > 35) continue;
    if (c.hazard != null && m <= 1500 && age <= const Duration(seconds: 30)) found.add(V2vWarning(WarningKind.hazard, c, m));
    if (age > _fresh) continue;
    // Oncoming traffic braking is not my problem.
    final sameWay = c.heading != null && angleBetween(me.heading!, c.heading!).abs() <= 45;
    if (c.braking && sameWay && m <= 300) found.add(V2vWarning(WarningKind.braking, c, m));
    // Within about 12 s of driving, and at least 60 m so a queue doesn't trigger it.
    if ((c.speed ?? 99) < 1 && me.speed >= 8 && m <= math.max(60, me.speed * 12)) found.add(V2vWarning(WarningKind.stopped, c, m));
  }
  if (found.isEmpty) return null;
  found.sort((a, b) => a.kind != b.kind ? a.kind.index.compareTo(b.kind.index) : a.metres.compareTo(b.metres));
  return found.first;
}

/// Spots hard braking in the GPS speed: at least 3.5 m/s² sustained between
/// two good fixes. Held for 4 s so a car that asks once a second can't miss it.
class BrakeDetector {
  Fix? _last;
  DateTime? _until;

  bool add(Fix f) {
    final p = _last;
    _last = f;
    if (p != null && f.accuracy <= 20 && p.accuracy <= 20) {
      final dt = f.at.difference(p.at).inMilliseconds / 1000;
      if (dt >= 0.4 && dt <= 3 && p.speed >= 5 && (p.speed - f.speed) / dt >= 3.5) _until = f.at.add(const Duration(seconds: 4));
    }
    return active(f.at);
  }

  bool active(DateTime now) => _until != null && now.isBefore(_until!);
}

/// What the QR holds: a link, so a normal camera app shows a helpful page. The
/// code is in the fragment, which never reaches a server.
String? codeFromQr(String raw) {
  final s = raw.trim();
  final frag = RegExp(r'^https://[^/]+/v#([A-Za-z0-9]{8,9})$').firstMatch(s)?.group(1);
  final c = (frag ?? s).toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
  // Eight characters from the server, or D and eight more made on a phone (v2v_direct.dart).
  return RegExp(r'^D?[A-HJ-NP-Z2-9]{8}$').hasMatch(c) ? c : null;
}
