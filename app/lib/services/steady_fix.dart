import 'dart:math' as math;

import 'v2v_logic.dart';

/// Keeps a parked car parked. A phone that lies still, above all indoors, gets a
/// position that wanders by tens of metres and sometimes a speed out of nowhere
/// (93 km/h on a desk, with 100 m accuracy). So a position is held until several
/// good readings in a row agree, in speed and in distance covered, that the phone
/// is really on the move; then every reading counts until it has stopped.
class SteadyFix {
  Fix? _held;
  bool _moving = false;
  int _slow = 0;
  final _going = <Fix>[], _elsewhere = <Fix>[];

  bool get moving => _moving;

  static double _between(Fix a, Fix b) => distanceM(a.lat, a.lng, b.lat, b.lng);

  /// Walking pace needs an exact position to be believed, driving a fair one.
  static bool _goes(Fix f) => f.accuracy <= 12 && f.speed >= .9 || f.accuracy <= 25 && f.speed >= 2;

  /// The position to use after reading [f]; null when [f] is too poor to use.
  Fix? add(Fix f) {
    final held = _held;
    if (held == null) return _hold(f);

    if (_moving) {
      if (f.accuracy > 50) return null;
      // Nothing on the road does 250 km/h: a stray reading.
      final dt = f.at.difference(held.at).inMilliseconds / 1000;
      if (dt > 0 && dt < 10 && _between(held, f) > 70 * dt + f.accuracy + held.accuracy) return null;
      _slow = f.speed < 1 ? _slow + 1 : 0;
      if (_slow >= 3) {
        _moving = false;
        return _hold(f);
      }
      return _held = f.heading != null ? f : Fix(lat: f.lat, lng: f.lng, accuracy: f.accuracy, speed: f.speed, heading: held.heading, at: f.at);
    }

    // Standing still: has it set off?
    _goes(f) ? _going.add(f) : _going.clear();
    if (_going.length >= 4) {
      final a = _going.first, s = f.at.difference(a.at).inMilliseconds / 1000;
      final fast = _going.fold<double>(0, (x, g) => x + g.speed) / _going.length;
      if (_between(a, f) >= math.max(3, fast * s * .5)) {
        _moving = true;
        _slow = 0;
        _going.clear();
        _elsewhere.clear();
        return _held = f;
      }
      _going.removeAt(0);
    }
    // A clearly better reading of the same place.
    if (f.accuracy < held.accuracy * .7 && _between(held, f) <= held.accuracy * 2 + 20) return _hold(f);
    // Or it was carried somewhere else while nothing good came in.
    if (f.accuracy <= 50 && _between(held, f) > math.max(20, 2.5 * f.accuracy)) {
      if (_elsewhere.isNotEmpty && _between(_elsewhere.last, f) > math.max(15, f.accuracy)) _elsewhere.clear();
      _elsewhere.add(f);
      if (_elsewhere.length >= 5) return _hold(f);
    } else if (f.accuracy <= 50) {
      _elsewhere.clear();
    }
    return _held = Fix(lat: held.lat, lng: held.lng, accuracy: held.accuracy, speed: 0, heading: held.heading, at: f.at);
  }

  Fix _hold(Fix f) {
    _going.clear();
    _elsewhere.clear();
    _slow = 0;
    return _held = Fix(lat: f.lat, lng: f.lng, accuracy: f.accuracy, speed: 0, heading: f.heading ?? _held?.heading, at: f.at);
  }
}
