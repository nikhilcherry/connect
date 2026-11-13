import 'package:connect/services/auto_scan.dart';
import 'package:connect/services/witness.dart';
import 'package:connect/services/witness_notify.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final at = DateTime(2026, 11, 13, 15, 5);
  PlateCandidate cand(String p, int n) => PlateCandidate(p, n, at, at, 0.8);
  Incident incident(List<PlateCandidate> plates) => Incident(at: at, peakG: 1, plates: plates);

  test('tells only the owners of cars that are on Connect, never the own car', () async {
    final sent = <String>[];
    final r = await tellNearbyOwners(
      incident([cand('KA01AB1234', 9), cand('MH12DE1433', 6), cand('KA05MN9999', 4), cand('DL3CAF0001', 3)]),
      own: {'KA05MN9999'},
      lookup: (p) async => p == 'MH12DE1433' ? null : 'CODE$p',
      send: (plate, code, kind, note) async => sent.add('$plate|$code|$kind|$note'),
      memory: PlateMemory(),
    );
    expect(r.map((n) => (n.plate, n.result)), [
      ('KA01AB1234', NoticeResult.told),
      ('MH12DE1433', NoticeResult.notOnConnect),
      ('KA05MN9999', NoticeResult.ownCar),
    ]); // the fourth plate is past the limit of three
    expect(sent, hasLength(1));
    expect(sent.single, startsWith('KA01AB1234|CODEKA01AB1234|accident|'));
    expect(sent.single, contains('3:05 PM'));
  });

  test('the same car is not told twice, and a failed send can be tried again', () async {
    final memory = PlateMemory();
    var calls = 0;
    var fail = true;
    Future<List<OwnerNotice>> run() => tellNearbyOwners(
          incident([cand('KA01AB1234', 5)]),
          own: const {},
          lookup: (p) async => 'C',
          send: (a, b, c, d) async {
            calls++;
            if (fail) throw Exception('no signal');
          },
          memory: memory,
        );
    expect((await run()).single.result, NoticeResult.failed);
    fail = false;
    expect((await run()).single.result, NoticeResult.told);
    expect((await run()).single.result, NoticeResult.alreadyTold);
    expect(calls, 2);
  });

  test('who was told survives the log', () {
    final i = incident([cand('KA01AB1234', 5)])..told.add('KA01AB1234');
    expect(Incident.fromJson(i.toJson()).told, ['KA01AB1234']);
    final old = i.toJson()..remove('told'); // an incident saved before this existed
    expect(Incident.fromJson(old).told, isEmpty);
  });
}
