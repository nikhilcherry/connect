// Drives the real car-to-car engine and screen against supabase/tests/sql/dev-server.mjs with a
// made-up GPS, and saves what the driver would see. Not part of `flutter test`: it needs the server.
//   (cd ../supabase/tests/sql && node dev-server.mjs) &   flutter test tool/v2v_check.dart
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:connect/config.dart';
import 'package:connect/data/app_state.dart';
import 'package:connect/main.dart';
import 'package:connect/screens/v2v_screen.dart';
import 'package:connect/services/v2v.dart';
import 'package:connect/services/v2v_logic.dart';
import 'package:connect/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const server = 'http://127.0.0.1:8199';
final out = Platform.environment['SHOTS'] ?? Directory.systemTemp.path;

class FakeGps extends GeolocatorPlatform {
  double lat = 12.97;
  final double lng = 77.59;
  double speed = 15;
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async => LocationPermission.whileInUse;
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) => Stream.periodic(const Duration(seconds: 1), (_) {
        lat += speed / 111194.9;
        return Position(latitude: lat, longitude: lng, timestamp: DateTime.now(), accuracy: 5, altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 1, speed: speed, speedAccuracy: 1);
      });
}

/// Another phone, by the same calls.
class OtherCar {
  OtherCar(this.state, this.gps, this.metres, {this.speed = 15});
  final AppState state;
  final FakeGps gps;
  final double metres;
  double speed;
  bool braking = false;
  Hazard? hazard;
  late String code;

  static Future<OtherCar> join(FakeGps gps, double metres, String reg, String make, String model, String colour) async {
    final db = SupabaseClient(server, 'x', authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit));
    await db.auth.signInAnonymously();
    final c = OtherCar(AppState(db), gps, metres);
    final row = await db.from('vehicles').insert({'reg_number': reg, 'make': make, 'model': model, 'colour': colour}).select().single();
    c.code = await db.rpc('v2v_start', params: {'p_vehicle': row['id'], 'p_share_onward': true}) as String;
    return c;
  }

  Future<List<RemoteCar>?> tick() => state.v2vTick(
      Fix(lat: gps.lat + metres / 111194.9, lng: gps.lng, accuracy: 5, speed: speed, heading: 0, at: DateTime.now()), braking: braking, hazard: hazard);
}

void main() {
  testWidgets('two phones and a third car, end to end', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1150));
    HttpOverrides.global = null;
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    for (final (family, files) in [('Manrope', ['manrope-400', 'manrope-600', 'manrope-700']), ('SpaceGrotesk', ['space-grotesk-500', 'space-grotesk-700'])]) {
      final l = FontLoader(family);
      for (final f in files) {
        l.addFont(Future.value(ByteData.sublistView(File('assets/fonts/$f.ttf').readAsBytesSync())));
      }
      await l.load();
    }
    final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync())))).load();
    }
    final gps = FakeGps();
    GeolocatorPlatform.instance = gps;
    final v = V2v.instance, key = GlobalKey();

    Future<void> shot(String name) async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(() async {
        final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 1.5);
        File('$out/$name.png').writeAsBytesSync((await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      });
    }

    Future<void> until(String what, bool Function() ok, List<OtherCar> others) async {
      final t = Stopwatch()..start();
      await tester.runAsync(() async {
        while (!ok()) {
          if (t.elapsed.inSeconds > 12) fail('never happened: $what (cars ${v.cars.length}, warning ${v.warning?.key})');
          for (final o in others) {
            await o.tick();
          }
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      });
      debugPrint('ok    $what (${t.elapsedMilliseconds} ms)');
    }

    // A drawn stand-in for the camera picture: another phone showing its QR.
    // ignore: invalid_use_of_visible_for_testing_member
    QrCamera.standIn = ColoredBox(
      color: const Color(0xFF6B7280),
      child: Center(
        child: Container(
          margin: const EdgeInsets.only(bottom: 36),
          color: Colors.white,
          padding: const EdgeInsets.all(8),
          child: QrImageView(data: Config.v2vUrl('EE5WRD6P'), size: 130, padding: EdgeInsets.zero),
        ),
      ),
    );
    final nobody = AppState(SupabaseClient(server, 'x', authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit)));
    await tester.pumpWidget(AppScope(state: nobody, child: RepaintBoundary(key: key, child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(), home: const V2vScreen()))));
    await shot('v2v-0-first');
    await tester.pumpWidget(const SizedBox());

    late AppState me;
    late OtherCar b, c;
    await tester.runAsync(() async {
      final db = SupabaseClient(server, 'x', authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit));
      await db.auth.signInAnonymously();
      me = AppState(db);
      await me.saveVehicle({'reg_number': 'KA01AB1234', 'make': 'Maruti Suzuki', 'model': 'Swift', 'colour': 'Grey'});
      expect(me.tag, isNotNull);
      v.offline = false; // this check is of the way through the server
      await v.start(me);
      b = await OtherCar.join(gps, 120, 'KA02BB2222', 'Tata', 'Punch', 'White');
      c = await OtherCar.join(gps, 800, 'KA03CC3333', 'Mahindra', 'Thar', 'Red');
      expect(await b.state.v2vJoin(v.code!), isTrue);
      expect(await c.state.v2vJoin(b.code), isTrue);
    });
    await tester.pumpWidget(AppScope(state: me, child: RepaintBoundary(key: key, child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(), home: const V2vScreen()))));

    await until('I see B directly, and C through B', () => v.cars.length == 2 && v.cars.every((x) => x.located) && v.me != null, [b, c]);
    expect(v.cars.where((x) => x.via != null).single.car, 'Red Mahindra Thar');
    expect(v.warning, isNull);
    await shot('v2v-1-calm');

    c.hazard = Hazard.breakdown;
    c.speed = 0;
    await until('C\'s breakdown reaches me through B', () => v.warning?.kind == WarningKind.hazard, [b, c]);
    await shot('v2v-2-hazard');

    b.braking = true;
    await until('B brakes hard and I am warned', () => v.warning?.kind == WarningKind.braking, [b, c]);
    await shot('v2v-3-braking');

    b.braking = false;
    c.hazard = null;
    gps.speed = 4;
    late List<RemoteCar> seen;
    await tester.runAsync(() async {
      for (var i = 0; i < 24; i++) {
        seen = (await b.tick())!;
        if (seen.any((x) => x.braking)) break;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    });
    expect(seen.any((x) => x.braking && x.car == 'Grey Maruti Suzuki Swift'), isTrue);
    debugPrint('ok    I brake hard and B hears it');

    await tester.runAsync(v.stop);
    await tester.runAsync(() async => expect((await b.tick())!.where((x) => x.via == null).length, 1, reason: 'after I stop, B only has C'));
    await tester.pumpWidget(const SizedBox());
    debugPrint('ok    ending my drive removes me from B');
  }, timeout: const Timeout(Duration(seconds: 80)));
}
