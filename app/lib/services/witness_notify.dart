import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import 'auto_scan.dart';
import 'witness.dart';

/// Witness mode's second half: the phone that is always watching around the
/// car also tells people. After a bump it takes the plates it read around that
/// moment, asks Connect which of those cars are on it, and sends each owner a
/// short neutral message. Cars that are not on Connect are left alone and
/// nobody is told about them.

/// Whether the always-on camera messages owners by itself. Kept on the phone.
class WitnessSettings {
  static final autoTell = ValueNotifier<bool>(true);
  static const _key = 'witness_auto_tell';

  static Future<void> load() async {
    try {
      autoTell.value = (await SharedPreferences.getInstance()).getBool(_key) ?? true;
    } catch (e) {
      debugPrint('witness settings unreadable: $e');
    }
  }

  static Future<void> setAutoTell(bool on) async {
    autoTell.value = on;
    try {
      await (await SharedPreferences.getInstance()).setBool(_key, on);
    } catch (e) {
      debugPrint('witness settings not saved: $e');
    }
  }
}

enum NoticeResult { told, notOnConnect, ownCar, alreadyTold, failed }

class OwnerNotice {
  const OwnerNotice(this.plate, this.result);
  final String plate;
  final NoticeResult result;
}

/// What the owner is told, written from what the camera recorded: when the
/// bump happened and that their car was in view. It accuses nobody.
String bumpMessage(DateTime at) =>
    tr('My car felt a bump at {time}, and yours was in view. Could you check it, or get in touch?', {'time': DateFormat('h:mm a').format(at)});

/// The same, after a crash. Still states only what happened and that their car
/// was in view.
String crashMessage(DateTime at) =>
    tr('My car was in a crash at {time}, and yours was in view. Please check yours, or get in touch.', {'time': DateFormat('h:mm a').format(at)});

/// Messages the owners of the plates around [incident] who are on Connect.
/// [own] are this phone's own plates (never messaged), [lookup] returns a
/// car's tag code or null, [send] delivers the message. At most [max] plates,
/// the most-seen first. A refused or failed send is forgotten in [memory] so a
/// later look can try again; a plate told in the last ten minutes is skipped.
Future<List<OwnerNotice>> tellNearbyOwners(
  Incident incident, {
  required Set<String> own,
  required Future<String?> Function(String plate) lookup,
  required Future<void> Function(String plate, String code, String kind, String note) send,
  required PlateMemory memory,
  int max = 3,
  void Function(OwnerNotice)? onNotice,
}) async {
  final out = <OwnerNotice>[];
  void add(OwnerNotice n) {
    out.add(n);
    onNotice?.call(n);
  }

  for (final c in incident.plates.take(max)) {
    final plate = c.plate;
    if (own.contains(plate)) {
      add(OwnerNotice(plate, NoticeResult.ownCar));
      continue;
    }
    if (memory.has(plate)) {
      add(OwnerNotice(plate, NoticeResult.alreadyTold));
      continue;
    }
    try {
      final code = await lookup(plate);
      if (code == null) {
        add(OwnerNotice(plate, NoticeResult.notOnConnect));
        continue;
      }
      memory.add(plate);
      await send(plate, code, 'accident', incident.crash ? crashMessage(incident.at) : bumpMessage(incident.at));
      add(OwnerNotice(plate, NoticeResult.told));
    } catch (e) {
      memory.forget(plate);
      debugPrint('witness could not tell $plate: $e');
      add(OwnerNotice(plate, NoticeResult.failed));
    }
  }
  return out;
}
