import 'dart:math' as math;

import 'package:connect/services/steady_fix.dart';
import 'package:connect/services/v2v_logic.dart';
import 'package:flutter_test/flutter_test.dart';

const m = 111194.9;
final t0 = DateTime(2026, 12, 29, 12);
Fix at(double north, double east, {double acc = 5, double speed = 0, int s = 0, double? heading}) =>
    Fix(lat: 13 + north / m, lng: 77 + east / (m * math.cos(13 * math.pi / 180)), accuracy: acc, speed: speed, heading: heading, at: t0.add(Duration(seconds: s)));
double off(Fix a, double north, double east) => distanceM(a.lat, a.lng, at(north, east).lat, at(north, east).lng);

void main() {
  test('a phone on a desk indoors stays put, whatever GPS dreams up', () {
    for (var seed = 0; seed < 30; seed++) {
      final r = math.Random(seed), f = SteadyFix();
      double g() => (r.nextDouble() + r.nextDouble() + r.nextDouble() - 1.5) / 1.5;
      final places = <(double, double)>{};
      Fix? last;
      var wn = 0.0, we = 0.0;
      for (var s = 0; s < 600; s++) {
        // Wandering error, as measured on a real phone: 20-41 m, now and then 100 m with a wild speed.
        final wild = r.nextInt(12) == 0, acc = wild ? 100.0 + r.nextInt(10) : 20.0 + r.nextInt(22);
        wn = wn * .9 + g() * acc * .25;
        we = we * .9 + g() * acc * .25;
        final speed = wild ? const [26.0, 13.0, 15.8][r.nextInt(3)] : const [0.0, 0.0, 0.0, .5, 1.7, 2.2][r.nextInt(6)];
        final out = f.add(at(wild ? wn * 3 : wn, wild ? we * 3 : we, acc: acc, speed: speed, s: s))!;
        expect(out.speed, 0);
        if (s > 20) places.add((out.lat, out.lng));
        last = out;
      }
      expect(f.moving, isFalse);
      expect(places.length, lessThanOrEqualTo(3), reason: 'seed $seed: moved ${places.length} times in ten minutes');
      expect(last!.at, t0.add(const Duration(seconds: 599)), reason: 'still fresh, not lost');
    }
  });

  test('a car sets off within a few seconds, is followed closely, and stops', () {
    final f = SteadyFix();
    for (var s = 0; s < 10; s++) {
      f.add(at(0, 0, s: s));
    }
    var north = 0.0, began = -1;
    for (var s = 10; s < 60; s++) {
      final v = math.min(14.0, (s - 9) * 2.0);
      north += v;
      final out = f.add(at(north, 0, speed: v, s: s, heading: 0))!;
      if (f.moving && began < 0) began = s;
      if (f.moving) expect(off(out, north, 0), lessThan(1));
    }
    expect(began - 10, lessThanOrEqualTo(5));
    late Fix out;
    for (var s = 60; s < 70; s++) {
      out = f.add(at(north + (s.isEven ? 3 : -3), 0, s: s))!;
    }
    expect(f.moving, isFalse);
    expect(out.speed, 0);
    expect(off(out, north, 0), lessThan(5));
    expect(out.heading, 0, reason: 'it still points the way it came');
  });

  test('walking outdoors is followed', () {
    final f = SteadyFix();
    late Fix out;
    for (var s = 0; s < 40; s++) {
      out = f.add(at(s * 1.3, 0, acc: 6, speed: 1.3, s: s, heading: 0))!;
    }
    expect(f.moving, isTrue);
    expect(off(out, 39 * 1.3, 0), lessThan(1));
  });

  test('a stray or poor reading during a drive is skipped, not followed', () {
    final f = SteadyFix();
    for (var s = 0; s < 20; s++) {
      f.add(at(s * 14, 0, speed: 14, s: s));
    }
    expect(f.moving, isTrue);
    expect(f.add(at(280, 0, acc: 100, speed: 14, s: 20)), isNull);
    expect(f.add(at(294, 900, speed: 14, s: 21)), isNull);
    expect(off(f.add(at(308, 0, speed: 14, s: 22))!, 308, 0), lessThan(1));
  });

  test('a better position is taken, and so is a new place', () {
    final f = SteadyFix()..add(at(60, 0, acc: 100));
    expect(off(f.add(at(0, 0, acc: 10, s: 1))!, 0, 0), lessThan(1));
    late Fix out;
    for (var s = 2; s < 9; s++) {
      out = f.add(at(400, 0, acc: 15, s: s))!;
    }
    expect(off(out, 400, 0), lessThan(1), reason: 'carried there while GPS was off');
  });
}
