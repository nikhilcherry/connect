import 'dart:io';

import '../l10n.dart';
import 'damage_detector.dart';
import 'plate_detector.dart';
import 'situation.dart';

/// What the phone makes of a photo of a parked car, entirely on the phone:
/// our damage detector first (if it sees damage, it says what), otherwise the
/// scene labeller. Null when neither finds anything worth telling the owner.
Future<Situation?> situationOfPhoto(File photo) async {
  try {
    final px = await Pixels.fromFile(photo, maxSide: 1600);
    final found = await (await DamageDetector.load()).detect(px);
    final s = situationFromDamage(found,
        label: (t) => tr(t.label), draft: (what) => tr('I can see damage on your car: {what}.', {'what': what}));
    if (s != null) return s;
  } catch (_) {}
  try {
    return await readSituation(photo);
  } catch (_) {
    return null;
  }
}
