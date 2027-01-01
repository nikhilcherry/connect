// Pictures of the main page with made-up cars, to look at without a phone.
//   SHOTS=/some/folder flutter test tool/map_shot.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:connect/services/v2v_logic.dart';
import 'package:connect/theme.dart';
import 'package:connect/widgets/drive_map.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final out = Platform.environment['SHOTS'] ?? Directory.systemTemp.path;
const m = 111194.9;

void main() {
  testWidgets('map', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 640));
    for (final (family, files) in [('Manrope', ['manrope-400', 'manrope-600', 'manrope-700'])]) {
      final l = FontLoader(family);
      for (final f in files) {
        l.addFont(Future.value(ByteData.sublistView(File('assets/fonts/$f.ttf').readAsBytesSync())));
      }
      await l.load();
    }
    final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
    for (final (name, gap, side, moving) in [('near', 140.0, 0.0, true), ('far', 1700.0, 600.0, true), ('parked', 12.0, 8.0, false)]) {
      final key = GlobalKey();
      for (var i = 0; i < 70; i++) {
        final y = moving ? i * 7.0 : 0.0, now = DateTime.now();
        await tester.pumpWidget(RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false, theme: buildTheme(),
            home: DriveMap(
              key: ValueKey(name), you: 'You', padding: const EdgeInsets.only(top: 60),
              me: Fix(lat: 12.97 + y / m, lng: 77.59, accuracy: moving ? 5 : 20, speed: moving ? 14 : 0, heading: moving ? 0 : null, at: now),
              cars: [
                RemoteCar(id: 'a', car: 'Red Thar', plate: 'KA05MX9999', lat: 12.97 + (y + gap) / m, lng: 77.59 + side / m, accuracy: 5, speed: moving ? 14 : 0, heading: moving ? 0 : null, ageMs: 200, receivedAt: now, braking: name == 'near' && i > 50),
                if (name == 'far') RemoteCar(id: 'b', car: 'White Swift', lat: 12.97 + (y - 5200) / m, lng: 77.62, accuracy: 5, speed: 9, heading: 250, ageMs: 300, receivedAt: now),
              ],
            ),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.runAsync(() async {
        final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
        File('$out/map-$name.png').writeAsBytesSync((await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      });
    }
    await tester.pumpWidget(const SizedBox());
  });
}
