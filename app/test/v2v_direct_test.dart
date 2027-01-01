import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:connect/config.dart';
import 'package:connect/data/app_state.dart';
import 'package:connect/main.dart';
import 'package:connect/screens/drive_screen.dart';
import 'package:connect/services/plate_watch.dart' show PlateVotes;
import 'package:connect/services/v2v.dart';
import 'package:connect/services/v2v_direct.dart';
import 'package:connect/services/v2v_logic.dart';
import 'package:connect/services/v2v_radio.dart';
import 'package:connect/theme.dart';
import 'package:connect/widgets/drive_map.dart';
import 'package:connect/widgets/plate_camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient, AuthClientOptions, AuthFlowType;

Fix at(double north, {double speed = 15}) =>
    Fix(lat: 12.97 + north / 111194.9, lng: 77.59, accuracy: 5, speed: speed, heading: 0, at: DateTime.now());

/// Phones within earshot of each other, half a second at a time.
class Air {
  Air(this.phones, {this.loss = 0, this.hears});
  final List<V2vDirect> phones;
  final double loss;
  final bool Function(V2vDirect from, V2vDirect to)? hears;
  final _rnd = math.Random(7);
  final log = <Uint8List>[];
  DateTime now = DateTime.now();

  void run(int slots) {
    for (var i = 0; i < slots; i++) {
      now = DateTime.now();
      for (final p in phones) {
        final f = p.next(now);
        if (f == null) continue;
        expect(f.length, V2vFrame.size);
        log.add(f);
        for (final q in phones) {
          if (q == p || hears?.call(p, q) == false || _rnd.nextDouble() < loss) continue;
          q.heard(f, now);
          q.heard(f, now); // every advert is heard more than once
        }
      }
    }
  }

  List<RemoteCar> seenBy(V2vDirect p) => p.cars(now);
}

V2vDirect phone(String name, double north, int seed) => V2vDirect(name: name, random: math.Random(seed))..me = at(north);

class FakeGps extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async => LocationPermission.whileInUse;
  Position get _here => Position(latitude: 12.97, longitude: 77.59, timestamp: DateTime.now(), accuracy: 30, altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 1, speed: 0, speedAccuracy: 1);
  @override
  Future<Position?> getLastKnownPosition({bool forceLocationManager = false}) async => _here;
  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) async => _here;
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) => Stream.periodic(
      const Duration(seconds: 1),
      (_) => Position(latitude: 12.97, longitude: 77.59, timestamp: DateTime.now(), accuracy: 5, altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 1, speed: 15, speedAccuracy: 1));
}

/// This phone's radio, wired to another simulated car.
class FakeRadio implements V2vRadio {
  FakeRadio(this.other);
  final V2vDirect other;
  static bool off = false;
  @override
  bool silent = false;
  Timer? _t;

  @override
  Future<void> start(void Function(Uint8List) onHeard, {bool ask = true}) async {
    if (off) throw RadioUnavailable();
    _t = Timer.periodic(const Duration(milliseconds: 500), (_) {
      final f = other.next(DateTime.now());
      if (f != null) onHeard(f);
    });
  }

  @override
  Future<void> say(Uint8List? f) async {
    if (f != null) other.heard(f, DateTime.now());
  }

  @override
  Future<void> stop() async => _t?.cancel();
}

void main() {
  test('one scan connects both ways, with names and positions', () {
    final a = phone('Grey Maruti Suzuki Swift', 0, 1), b = phone('White Tata Punch', 120, 2);
    final air = Air([a, b]);
    air.run(4);
    expect(air.log, isEmpty, reason: 'nothing is sent before anyone scans');
    expect(b.join(a.code), isTrue);
    air.run(12);
    final seen = air.seenBy(a).single, back = air.seenBy(b).single;
    expect(b.linked(a.code), isTrue);
    expect(seen.car, 'White Tata Punch');
    expect(back.car, 'Grey Maruti Suzuki Swift');
    expect(distanceM(12.97, 77.59, seen.lat!, seen.lng!), closeTo(120, .1));
    expect(seen.speed, closeTo(15, .2));
    expect(seen.heading, closeTo(0, 1));
    expect(seen.via, isNull);
    expect(seen.ageMs, lessThan(1000));
  });

  test('works with half of everything lost', () {
    final a = phone('A', 0, 1), b = phone('White Hyundai Creta', 80, 2);
    b.join(a.code);
    final air = Air([a, b], loss: .5)..run(60);
    final q = a.quality(DateTime.now()).single;
    expect(q.missed / (q.got + q.missed), closeTo(.5, .2));
    expect(air.seenBy(a).single.car, 'White Hyundai Creta');
    expect(air.seenBy(b).single.located, isTrue);
  });

  test('a car is shown as near, far, or both, and the quicker copy counts', () {
    final a = phone('A', 0, 1), b = phone('B', 120, 2);
    b.join(a.code);
    expect(b.nextOut(DateTime.now())!.room, a.rooms.single);
    expect(a.rooms.single, isNot(contains(a.code)));
    void send({required bool air, required bool net}) {
      final now = DateTime.now(), f = b.next(now)!;
      if (net) expect(a.heard(f, now, net: true), isTrue);
      if (air) expect(a.heard(f, now), !net);
    }

    send(air: false, net: true);
    expect((a.cars(DateTime.now()).single.near, a.cars(DateTime.now()).single.online), (false, true));
    send(air: true, net: true);
    expect((a.cars(DateTime.now()).single.near, a.cars(DateTime.now()).single.online), (true, true));
    final later = DateTime.now().add(const Duration(seconds: 7));
    expect(a.lost(later), isTrue);
    expect(a.heard(b.next(DateTime.now())!, later), isTrue, reason: 'internet gone, Bluetooth carries on');
    expect((a.cars(later).single.near, a.cars(later).single.online), (true, false));
    expect(a.lost(later), isFalse);
  });

  test('braking and hazards arrive, and raise the warning', () {
    final a = phone('A', 0, 1), b = phone('B', 120, 2);
    b.join(a.code);
    final air = Air([a, b])..run(6);
    expect(worstWarning(a.me, air.seenBy(a), DateTime.now()), isNull);
    b
      ..braking = true
      ..hurry();
    air.run(1);
    expect(worstWarning(a.me, air.seenBy(a), DateTime.now())!.kind, WarningKind.braking);
    for (final h in Hazard.values) {
      b
        ..hazard = h
        ..hurry();
      air.run(1);
      expect(air.seenBy(a).single.hazard, h);
    }
  });

  test('the middle car passes on a car I cannot hear, unless that car said no', () {
    final a = phone('A', 0, 1), b = phone('Blue B', 200, 2), c = phone('Red Mahindra Thar', 800, 3)..hazard = Hazard.breakdown;
    b.join(a.code);
    c.join(b.code);
    bool near(V2vDirect x, V2vDirect y) => x == b || y == b;
    final air = Air([a, b, c], hears: near)..run(60);
    final far = air.seenBy(a).singleWhere((x) => x.via != null);
    expect(far.car, 'Red Mahindra Thar');
    expect(far.hazard, Hazard.breakdown);
    expect(far.via, air.seenBy(a).singleWhere((x) => x.via == null).id);
    expect(distanceM(12.97, 77.59, far.lat!, far.lng!), closeTo(800, .1));

    final c2 = phone('C2', 800, 4)..shareOnward = false;
    final b2 = phone('B2', 200, 5)..join(a.code);
    c2.join(b2.code);
    final quiet = Air([a, b2, c2], hears: (x, y) => x == b2 || y == b2)..run(60);
    expect(quiet.seenBy(b2).map((x) => x.car), contains('C2'));
    expect(quiet.seenBy(a).map((x) => x.car), isNot(contains('C2')));
  });

  test('strangers, tampering and replays get nothing', () {
    final a = phone('A', 0, 1), b = phone('Blackbird', 120, 2), spy = phone('Spy', 50, 3);
    b.join(a.code);
    final air = Air([a, b, spy])..run(20);
    expect(air.seenBy(spy), isEmpty);
    expect(air.log.any((f) => String.fromCharCodes(f).contains('Blackbird')), isFalse, reason: 'nothing readable on the air');

    final f = b.next(DateTime.now())!;
    for (var i = 0; i < f.length; i++) {
      expect(a.heard(Uint8List.fromList(f)..[i] ^= 1, DateTime.now()), isFalse, reason: 'byte $i changed');
    }
    expect(a.heard(f, DateTime.now()), isTrue);
    expect(a.heard(f, DateTime.now()), isFalse, reason: 'replayed');
    for (final junk in [<int>[], [0xC8], List.filled(27, 0xC8), List.filled(40, 1)]) {
      expect(a.heard(junk, DateTime.now()), isFalse);
    }
  });

  test('a car out of range is called lost, its position goes, and it comes back by itself', () {
    final a = phone('A', 0, 1), b = phone('B', 120, 2);
    b.join(a.code);
    Air([a, b]).run(8);
    final t = DateTime.now();
    expect(a.lost(t), isFalse);
    expect(a.lost(t.add(const Duration(seconds: 7))), isTrue);
    final old = a.cars(t.add(const Duration(seconds: 31))).single;
    expect(old.located, isTrue, reason: 'it stays on the map, as a guess');
    expect(old.age(t.add(const Duration(seconds: 31)))!.inSeconds, greaterThanOrEqualTo(30));
    expect(old.car, 'B');
    expect(a.cars(t.add(const Duration(minutes: 4))).single.located, isFalse, reason: 'not for ever');
    expect(a.next(t.add(const Duration(minutes: 30))), isNotNull, reason: 'keeps calling');
    Air([a, b]).run(2);
    expect(a.lost(DateTime.now()), isFalse);
    expect(a.cars(DateTime.now()).single.located, isTrue);
  });

  test('hearing only a name does not freshen an old position', () {
    final a = phone('A', 0, 1), b = phone('Beta', 120, 2);
    b.join(a.code);
    Air([a, b]).run(8);
    final later = DateTime.now().add(const Duration(seconds: 40));
    Uint8List? f;
    do {
      f = b.next(DateTime.now());
    } while (V2vFrame.open(LinkKey(a.code), f!)![0] & 0x80 == 0);
    expect(a.heard(f, later), isTrue);
    expect(a.cars(later).single.age(later)!.inSeconds, greaterThanOrEqualTo(39));
  });

  test('a car whose GPS drops out keeps its last position, getting older, and its hazard still comes through', () {
    final a = phone('A', 0, 1), b = phone('B', 120, 2);
    b.join(a.code);
    Air([a, b]).run(6);
    final was = a.cars(DateTime.now()).single;
    b
      ..me = null
      ..hazard = Hazard.breakdown
      ..hurry();
    final later = DateTime.now().add(const Duration(seconds: 9));
    a.heard(b.next(DateTime.now())!, later);
    final now = a.cars(later).single;
    expect((now.lat, now.lng), (was.lat, was.lng));
    expect(now.age(later)!.inSeconds, greaterThanOrEqualTo(9), reason: 'never passed off as new');
    expect(now.hazard, Hazard.breakdown);
    expect(worstWarning(a.me, [RemoteCar(id: 'x', lat: now.lat, lng: now.lng, accuracy: 5, speed: 15, heading: 0, braking: true, ageMs: 9000, receivedAt: later)], later), isNull);
  });

  test('an app that was closed carries on as the same car', () {
    final a = phone('A', 0, 1), b = phone('B', 120, 2);
    b.join(a.code);
    Air([a, b]).run(30);
    final again = V2vDirect.resume(jsonDecode(jsonEncode(b.toJson())) as Map<String, dynamic>, name: 'B', now: DateTime.now())!..me = at(90);
    final host = V2vDirect.resume(jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>, name: 'A', now: DateTime.now())!..me = at(0);
    Air([a, again]).run(8);
    expect(a.cars(DateTime.now()), hasLength(1), reason: 'no ghost of the old self');
    expect(distanceM(12.97, 77.59, a.cars(DateTime.now()).single.lat!, 77.59), closeTo(90, .1));
    Air([host, again]).run(8);
    expect(host.cars(DateTime.now()).single.car, 'B', reason: 'the one who showed the QR can come back too');
    expect(host.code, a.code);
    expect(V2vDirect.resume(b.toJson(), name: 'B', now: DateTime.now().add(const Duration(hours: 13))), isNull);
    expect(V2vDirect.resume({'x': 1}, name: 'B', now: DateTime.now()), isNull);
  });

  test('links left from pairing before do not slow down the live one', () {
    final a = phone('A', 0, 1), b = phone('B', 120, 2);
    for (final old in ['DAAAAAAAA', 'DBBBBBBBB', 'DCCCCCCCC']) {
      b.join(old);
    }
    b.join(a.code);
    a.next(DateTime.now());
    final later = DateTime.now().add(const Duration(seconds: 40));
    expect(a.heard(b.next(DateTime.now())!, later) || true, isTrue);
    b.heard(V2vFrame.seal(LinkKey(a.code), 77, 1, Uint8List(16)), later);
    final sent = [for (var i = 0; i < 60; i++) b.nextOut(later)!.room];
    expect(sent.where((r) => r == a.rooms.single).length, greaterThan(40));
    expect(sent.toSet(), hasLength(4), reason: 'the others are still called now and then');
  });

  test('a car that ends its drive and scans again replaces its old self', () {
    final a = phone('A', 0, 1), b = phone('Red Thar', 120, 2)..join(a.code);
    Air([a, b]).run(12);
    final again = phone('Red Thar', 130, 3)..join(a.code), later = DateTime.now().add(const Duration(seconds: 8));
    for (var i = 0; i < 12; i++) {
      a.heard(again.next(DateTime.now())!, later);
    }
    expect(a.cars(later).map((c) => c.car), ['Red Thar']);
    expect(a.cars(later).single.located, isTrue);
  });

  test('disconnecting changes the QR, so the other car hears nothing more', () {
    final a = phone('A', 0, 1), b = phone('B', 120, 2);
    b.join(a.code);
    final air = Air([a, b])..run(8);
    final was = a.code;
    a.disconnect(air.seenBy(a).single.id);
    expect(a.code, isNot(was));
    air.run(4);
    expect(a.cars(DateTime.now()), isEmpty);
    expect(a.next(DateTime.now()), isNull);
  });

  test('the QR carries the code, and says which kind it is', () {
    final code = phone('A', 0, 1).code;
    expect(codeFromQr(Config.v2vUrl(code)), code);
    expect(codeFromQr('${code[0]} ${code.substring(1, 5)} ${code.substring(5)}'.toLowerCase()), code);
    expect(V2vDirect.isDirect(code), isTrue);
    expect(V2vDirect.isDirect('DE5WRD6P'), isFalse, reason: 'a server code may start with D');
    expect(phone('A', 0, 1).join(code), isFalse, reason: 'my own');
  });

  test('a long or non-English name survives', () {
    for (final n in ['सफ़ेद मारुति सुज़ुकी स्विफ़्ट डिज़ायर', 'White Mercedes-Benz GLE 450d 4MATIC Coupe AMG Line Long']) {
      final a = phone('A', 0, 1), b = phone(n, 10, 2);
      b.join(a.code);
      final got = (Air([a, b])..run(30)).seenBy(a).single.car!;
      expect(n, startsWith(got));
      expect(got.length, greaterThan(10));
    }
  });

  group('number plates', () {
    test('reading a plate connects both cars, and shows whose plate it is', () {
      final a = phone('White Swift', 0, 1)..listenAt('KA01AB1234'), b = phone('Red Thar', 60, 2)..listenAt('KA05MX9999');
      final air = Air([a, b])..run(6);
      expect(air.log, isEmpty, reason: 'nothing is sent until a camera reads a plate');
      a.call('KA05MX9999');
      expect(a.calling('KA05MX9999'), isTrue);
      air.run(20);
      expect(a.connectedTo('KA05MX9999'), isTrue);
      expect(air.seenBy(a).single.car, 'Red Thar');
      expect(air.seenBy(a).single.plate, 'KA05MX9999');
      expect(air.seenBy(b).single.car, 'White Swift', reason: 'the car that was seen gets the other one too');
      expect(air.seenBy(b).single.plate, isNull, reason: 'it never read that plate');
    });

    test('over the internet only a car that is really near is answered', () {
      final b = phone('Red Thar', 0, 2)..listenAt('KA05MX9999');
      V2vDirect at_(double m, int seed) => V2vDirect(name: 'X', random: math.Random(seed))..me = at(m);
      bool heardFrom(V2vDirect caller, {bool net = true}) {
        final before = b.cars(DateTime.now()).length;
        caller.call('KA05MX9999');
        for (var i = 0; i < 12; i++) {
          b.heard(caller.next(DateTime.now())!, DateTime.now(), net: net);
        }
        return b.cars(DateTime.now()).length > before;
      }

      expect(heardFrom(at_(20000, 5)), isFalse, reason: 'somebody who only knows the plate');
      expect(heardFrom(at_(20000, 6)..me = null), isFalse, reason: 'or who won\'t say where');
      expect(heardFrom(at_(200, 7)), isTrue);
      expect(heardFrom(at_(20000, 8)..me = null, net: false), isTrue, reason: 'Bluetooth proves it is near');
    });

    test('two cars looking at the same plate do not get mixed up with its owner', () {
      final owner = phone('Owner', 0, 1)..listenAt('KA05MX9999'), x = phone('X', 20, 2), y = phone('Y', 30, 3);
      x.call('KA05MX9999');
      y.call('KA05MX9999');
      final air = Air([owner, x, y])..run(40);
      expect(air.seenBy(x).where((c) => c.plate == 'KA05MX9999').map((c) => c.car), ['Owner']);
      expect(air.seenBy(owner).map((c) => c.car).toSet(), {'X', 'Y'});
    });

    test('a plate that does not answer is given up, and my own plate stays mine after a restart', () {
      final a = phone('A', 0, 1)..listenAt('KA01AB1234')..call('MH12ZZ0001');
      expect(a.next(DateTime.now().add(const Duration(seconds: 25))), isNull);
      expect(a.calling('MH12ZZ0001'), isFalse);
      final b = phone('B', 30, 2)..call('KA01AB1234');
      final air = Air([a, b])..run(20);
      expect(air.seenBy(a), hasLength(1));
      final again = V2vDirect.resume(jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>, name: 'A', now: DateTime.now())!..listenAt('KA01AB1234');
      expect(again.code, a.code);
      b.me = at(30000);
      for (var i = 0; i < 6; i++) {
        again.heard(b.next(DateTime.now())!, DateTime.now(), net: true);
      }
      expect(again.cars(DateTime.now()), hasLength(1), reason: 'already connected before, so distance no longer matters');
      a.disconnect(air.seenBy(a).single.id);
      air.run(6);
      expect(air.seenBy(a), isEmpty, reason: 'shut out until the next drive');
    });

    test('a plate counts once it has been read twice the same', () {
      final v = PlateVotes(), t = DateTime(2026);
      expect(v.add('KA01AB1234', t), isFalse);
      expect(v.add('KA01AB1284', t.add(const Duration(seconds: 1))), isFalse, reason: 'a misread');
      expect(v.add('KA01AB1234', t.add(const Duration(seconds: 2))), isTrue);
      expect(v.add('KA05MX9999', t.add(const Duration(seconds: 3))), isFalse);
      expect(v.add('KA05MX9999', t.add(const Duration(seconds: 9))), isFalse, reason: 'too long ago');
    });
  });

  testWidgets('the main page: type plate and car, the camera reads a plate, both connect, end', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 860));
    SharedPreferences.setMockInitialValues({});
    GeolocatorPlatform.instance = FakeGps();
    PlateCamera.standIn = const ColoredBox(color: Colors.grey);
    final other = phone('Red Thar', 120, 9)..listenAt('KA05MX9999');
    V2v.newRadio = () => FakeRadio(other);
    final db = SupabaseClient('http://127.0.0.1:1', 'x', authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit));
    await tester.pumpWidget(AppScope(state: AppState(db), child: MaterialApp(theme: buildTheme(), home: const DriveScreen(home: true))));
    Future<void> wait(int halves) async {
      for (var i = 0; i < halves; i++) {
        other.me = at(120);
        await tester.pump(const Duration(milliseconds: 500));
      }
    }

    await wait(2);
    expect(tester.widget<DriveMap>(find.byType(DriveMap)).me?.lat, 12.97, reason: 'the map knows where I am before the drive starts');
    await tester.tap(find.text('Start driving'));
    await wait(1);
    expect(V2v.instance.running, isFalse);
    expect(find.textContaining('Type it as it is on the car'), findsOneWidget);
    expect(find.textContaining('Type your car'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'ka 01 ab 1234');
    await tester.enterText(find.byType(TextField).last, 'White Swift');
    await wait(1);
    await tester.tap(find.text('Start driving'));
    await wait(3);
    expect(V2v.instance.running, isTrue);
    expect(find.text('Looking for cars around you'), findsOneWidget);

    final cam = tester.widget<PlateCamera>(find.byType(PlateCamera));
    cam.onPlate('KA01AB1234');
    expect(cam.status!('KA01AB1234'), 'That\'s your own car');
    cam.onPlate('KA05MX9999');
    expect(cam.status!('KA05MX9999'), 'Calling this car…');
    await wait(10);
    expect(cam.status!('KA05MX9999'), 'Connected');
    expect(find.text('Connected cars: 1'), findsOneWidget);
    expect(other.cars(DateTime.now()).single.car, 'White Swift');

    await tester.tap(find.byTooltip('Around you'));
    await wait(3);
    expect(find.byType(CustomPaint), findsWidgets);
    expect(find.text('Red Thar'), findsOneWidget);
    expect(find.textContaining('KA05MX9999'), findsOneWidget);
    await tester.tap(find.byTooltip('Disconnect'));
    await wait(2);
    expect(find.text('Red Thar'), findsNothing);
    cam.onPlate('KA05MX9999');
    await wait(6);
    expect(V2v.instance.cars, isEmpty, reason: 'the camera may still see it; a hang-up holds');
    await tester.tap(find.text('End drive').last);
    await wait(2);
    expect(V2v.instance.running, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  });
}
