import 'dart:ui';

import 'package:connect/services/auto_scan.dart';
import 'package:connect/services/plate_detector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const frame = Size(480, 640);
  PlateBox box({double x = 200, double w = 120, double score = 0.8}) => PlateBox(x, 300, x + w, 340, score);

  group('PlateSteady', () {
    test('fires once after the plate stays in view, then starts over', () {
      final s = PlateSteady(needed: 3);
      expect(s.feed([box()], frame), isFalse);
      expect(s.feed([box()], frame), isFalse);
      expect(s.feed([box()], frame), isTrue);
      expect(s.feed([box()], frame), isFalse); // counting again, not firing every frame
    });

    test('losing the plate resets the count', () {
      final s = PlateSteady(needed: 3);
      s.feed([box()], frame);
      s.feed([box()], frame);
      expect(s.feed(const [], frame), isFalse);
      expect(s.feed([box()], frame), isFalse);
      expect(s.feed([box()], frame), isFalse);
      expect(s.feed([box()], frame), isTrue);
    });

    test('ignores faint and tiny boxes', () {
      final s = PlateSteady(needed: 2);
      expect(s.feed([box(score: 0.3)], frame), isFalse);
      expect(s.feed([box(score: 0.3)], frame), isFalse);
      expect(s.feed([box(w: 20)], frame), isFalse);
      expect(s.feed([box(w: 20)], frame), isFalse);
    });

    test('a plate sweeping across the frame is not steady', () {
      final s = PlateSteady(needed: 3);
      expect(s.feed([box(x: 20)], frame), isFalse);
      expect(s.feed([box(x: 220)], frame), isFalse); // jumped a third of the frame
      expect(s.feed([box(x: 340)], frame), isFalse);
      // held still afterwards, it counts from the new place
      expect(s.feed([box(x: 340)], frame), isFalse);
      expect(s.feed([box(x: 342)], frame), isTrue);
    });

    test('reads the biggest plate when several are in view', () {
      final s = PlateSteady(needed: 2);
      final far = box(x: 20, w: 70);
      final near = box(x: 250, w: 150);
      expect(s.feed([far, near], frame), isFalse);
      // the near one stays put while the far one disappears: same plate, still steady
      expect(s.feed([near], frame), isTrue);
    });
  });

  group('PlateMemory', () {
    test('remembers a plate for the hold time only', () {
      var t = DateTime(2026, 11, 13, 12);
      final m = PlateMemory(hold: const Duration(minutes: 10), now: () => t);
      expect(m.has('KA01AB1234'), isFalse);
      m.add('KA01AB1234');
      expect(m.has('KA01AB1234'), isTrue);
      t = t.add(const Duration(minutes: 11));
      expect(m.has('KA01AB1234'), isFalse);
    });

    test('forget lets a failed send be tried again', () {
      final m = PlateMemory();
      m.add('KA01AB1234');
      m.forget('KA01AB1234');
      expect(m.has('KA01AB1234'), isFalse);
    });
  });
}
