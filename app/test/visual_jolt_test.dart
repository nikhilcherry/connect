import 'dart:typed_data';

import 'package:connect/services/visual_jolt.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime(2026, 11, 13, 15);
  List<int> flat(int v) => List<int>.filled(16 * 24, v);

  test('lumaGrid samples the luma plane on a coarse grid', () {
    const w = 64, h = 96, stride = 80; // rows padded to 80 bytes
    final y = Uint8List(stride * h);
    for (var r = 0; r < h; r++) {
      for (var c = 0; c < w; c++) {
        y[r * stride + c] = c < w ~/ 2 ? 10 : 200; // left half dark, right half bright
      }
    }
    final g = lumaGrid(y, width: w, height: h, rowStride: stride);
    expect(g.length, 16 * 24);
    expect(g[0], 10);
    expect(g[15], 200);
    expect(g[23 * 16 + 15], 200);
  });

  test('gridDiff is the mean absolute change', () {
    expect(gridDiff(flat(10), flat(40)), 30);
    expect(gridDiff(flat(10), flat(10)), 0);
    expect(gridDiff(flat(10), [1, 2]), 0); // mismatched grids say nothing
  });

  group('JoltDetector', () {
    test('a calm scene never jolts, even with a little flicker', () {
      final d = JoltDetector();
      for (var i = 0; i < 40; i++) {
        expect(d.feed(flat(100 + (i.isEven ? 3 : 0)), t0.add(Duration(milliseconds: i * 100))), isFalse);
      }
      expect(d.lastJolt, isNull);
    });

    test('a sudden lurch is one jolt, and the shaking after it is not another', () {
      final d = JoltDetector();
      for (var i = 0; i < 20; i++) {
        d.feed(flat(100), t0.add(Duration(milliseconds: i * 100)));
      }
      final at = t0.add(const Duration(seconds: 3));
      expect(d.feed(flat(180), at), isTrue);
      expect(d.feed(flat(60), at.add(const Duration(milliseconds: 100))), isFalse);
      expect(d.lastJolt, at);
    });

    test('a busy road (large steady change) does not count as a crash', () {
      final d = JoltDetector();
      var fired = false;
      for (var i = 0; i < 40; i++) {
        // swings of 20 every frame is normal here, below the minimum for a jolt
        fired |= d.feed(flat(i.isEven ? 100 : 120), t0.add(Duration(milliseconds: i * 100)));
      }
      expect(fired, isFalse);
    });
  });

  group('looksLikeCrash', () {
    final bump = t0;
    test('a very hard knock is a crash by itself', () {
      expect(looksLikeCrash(peakG: 5, bumpAt: bump), isTrue);
    });
    test('a firm one needs the picture to have lurched at the same moment', () {
      expect(looksLikeCrash(peakG: 2.2, bumpAt: bump), isFalse);
      expect(looksLikeCrash(peakG: 2.2, bumpAt: bump, joltAt: bump.add(const Duration(milliseconds: 900))), isTrue);
      expect(looksLikeCrash(peakG: 2.2, bumpAt: bump, joltAt: bump.subtract(const Duration(seconds: 30))), isFalse);
    });
    test('a light knock is never a crash, nor is a mark made by hand', () {
      expect(looksLikeCrash(peakG: 0.9, bumpAt: bump, joltAt: bump), isFalse);
      expect(looksLikeCrash(peakG: 9, bumpAt: bump, manual: true), isFalse);
    });
  });
}
