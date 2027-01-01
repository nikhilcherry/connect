import 'package:connect/config.dart';
import 'package:connect/data/app_state.dart';
import 'package:connect/main.dart';
import 'package:connect/screens/drive_screen.dart';
import 'package:connect/screens/v2v_screen.dart';
import 'package:connect/services/v2v_logic.dart';
import 'package:connect/widgets/drive_map.dart';
import 'package:connect/widgets/plate_camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient, AuthClientOptions, AuthFlowType;

final t0 = DateTime(2026, 12, 24, 12);
const mPerDeg = 111194.9; // metres per degree of latitude

/// Me, driving north at 15 m/s.
Fix me({double speed = 15, double? heading = 0, double accuracy = 5, DateTime? at}) =>
    Fix(lat: 12.97, lng: 77.59, accuracy: accuracy, speed: speed, heading: heading, at: at ?? t0);

/// A car [north] metres ahead of me.
RemoteCar car(double north, {double? speed = 15, double? heading = 0, bool braking = false, Hazard? hazard, int age = 500, String? via, double accuracy = 5}) => RemoteCar(
      id: 'c$north', car: 'White Tata Punch', via: via, lat: 12.97 + north / mPerDeg, lng: 77.59, accuracy: accuracy,
      speed: speed, heading: heading, braking: braking, hazard: hazard, ageMs: age, receivedAt: t0);

WarningKind? kind(Fix? f, List<RemoteCar> c) => worstWarning(f, c, t0)?.kind;

void main() {
  test('distance, bearing and side', () {
    expect(distanceM(12.97, 77.59, 12.98, 77.59), closeTo(1112, 1));
    expect(bearingDeg(12.97, 77.59, 12.97, 77.60), closeTo(90, .1));
    expect(angleBetween(350, 10), 20);
    expect(angleBetween(10, 350), -20);
    expect(sideOf(me(), car(100)), Side.ahead);
    expect(sideOf(me(heading: 180), car(100)), Side.behind);
    expect(sideOf(me(heading: 90), car(100)), Side.left);
    expect(sideOf(me(heading: null), car(100)), isNull);
  });

  test('a car ahead braking hard warns; behind, oncoming or far away does not', () {
    expect(kind(me(), [car(120, braking: true)]), WarningKind.braking);
    expect(kind(me(), [car(-120, braking: true)]), isNull);
    expect(kind(me(), [car(120, braking: true, heading: 180)]), isNull);
    expect(kind(me(), [car(600, braking: true)]), isNull);
  });

  test('a stopped car ahead warns in time for my speed, but a queue does not', () {
    expect(kind(me(), [car(150, speed: 0, heading: null)]), WarningKind.stopped);
    expect(kind(me(), [car(400, speed: 0)]), isNull);
    expect(kind(me(speed: 4), [car(20, speed: 0)]), isNull);
  });

  test('a hazard passed on by another car warns from further away', () {
    final w = worstWarning(me(), [car(900, hazard: Hazard.breakdown, speed: 0, via: 'b')], t0)!;
    expect(w.kind, WarningKind.hazard);
    expect(w.metres, closeTo(900, 1));
  });

  test('braking outranks a hazard, and the nearest comes first', () {
    expect(kind(me(), [car(500, hazard: Hazard.blocked), car(200, braking: true)]), WarningKind.braking);
    expect(worstWarning(me(), [car(200, braking: true), car(90, braking: true)], t0)!.metres, closeTo(90, 1));
  });

  test('old or vague positions never raise a braking warning', () {
    expect(kind(me(), [car(120, braking: true, age: 5000)]), isNull);
    expect(kind(me(), [car(120, braking: true, accuracy: 80)]), isNull);
    expect(kind(me(accuracy: 60), [car(120, braking: true)]), isNull);
    expect(kind(me(at: t0.subtract(const Duration(seconds: 10))), [car(120, braking: true)]), isNull);
    expect(kind(null, [car(120, braking: true)]), isNull);
    expect(kind(me(speed: 0), [car(120, braking: true)]), isNull);
  });

  test('hard braking is spotted from GPS speed and held for four seconds', () {
    final b = BrakeDetector();
    bool at(int s, double v, {double acc = 5}) => b.add(me(speed: v, accuracy: acc, at: t0.add(Duration(seconds: s))));
    expect(at(0, 15), isFalse);
    expect(at(1, 13), isFalse, reason: 'ordinary slowing down');
    expect(at(2, 8), isTrue);
    expect(at(5, 8), isTrue);
    expect(at(7, 8), isFalse);
    expect(at(8, 2, acc: 50), isFalse, reason: 'a bad fix proves nothing');
  });

  test('a lost car is imagined to carry on, then to come to rest', () {
    double metres(int s, {double? heading = 0}) {
      final c = car(0, speed: 15, heading: heading, age: s * 1000), e = estimate(c, t0);
      return distanceM(c.lat!, c.lng!, e.lat, e.lng);
    }

    expect(metres(1), closeTo(15, 1));
    expect(metres(5), inInclusiveRange(55, 75));
    expect(metres(70) - metres(60), lessThan(1), reason: 'at rest by then');
    expect(metres(180), lessThan(181));
    expect(metres(10, heading: null), 0, reason: 'no idea which way');
  });

  test('the map zooms out at once, but in only when things have settled', () {
    final z = SteadyZoom();
    DateTime s(int n) => t0.add(Duration(seconds: n));
    expect(z.next(16, s(0)), 16);
    expect(z.next(14, s(1)), 14, reason: 'a car is farther away');
    expect(z.next(17, s(2)), 14, reason: 'it vanished for a moment');
    expect(z.next(14, s(5)), 14);
    expect(z.next(17, s(6)), 14);
    expect(z.next(17, s(14)), 14);
    expect(z.next(17, s(17)), 17, reason: 'it stayed that way');
    expect(z.next(17.5, s(40)), 17, reason: 'not worth moving for');
  });

  test('only a connect QR or its code is accepted', () {
    expect(codeFromQr(Config.v2vUrl('EE5WRD6P')), 'EE5WRD6P');
    expect(codeFromQr('ee5w rd6p'), 'EE5WRD6P');
    expect(codeFromQr(Config.tagUrl('EE5WRD6P')), isNull, reason: 'a windshield tag is not a pairing code');
    expect(codeFromQr('https://example.com'), isNull);
    expect(codeFromQr('EE5WRD60'), isNull);
  });

  test('server rows are read, including ones with the position withheld', () {
    final c = RemoteCar.fromJson({'id': 'x', 'car': null, 'via': null, 'age_ms': null, 'lat': null, 'braking': false, 'hazard': 'new-kind'}, t0);
    expect(c.located, isFalse);
    expect(c.age(t0), isNull);
    expect(c.hazard, isNull);
    expect(RemoteCar.fromJson({'id': 'x', 'age_ms': 700, 'lat': 12, 'lng': 77.5}, t0).age(t0.add(const Duration(seconds: 1)))!.inMilliseconds, 1700);
  });

  testWidgets('the main page is a map with the camera on, and says who can see you', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    PlateCamera.standIn = const ColoredBox(color: Colors.grey);
    final db = SupabaseClient('http://127.0.0.1:1', 'x', authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit));
    await tester.pumpWidget(AppScope(state: AppState(db), child: const MaterialApp(home: DriveScreen(home: true))));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(DriveMap), findsOneWidget);
    expect(find.byType(PlateCamera), findsOneWidget, reason: 'the camera is on from the start');
    expect(find.text('Demo map: streets are made up'), findsOneWidget);
    expect(find.textContaining('sees where you are'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the radar draws with cars all around, near and far', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: CustomPaint(size: const Size(300, 260), painter: RadarPainter(me(), [car(100, braking: true), car(-3000, via: 'c100.0', heading: null), car(50000, age: 9000)], t0, you: 'You')),
    ));
    expect(tester.takeException(), isNull);
  });
}
