import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The code that brings an account back after a reinstall or on a new phone.
///
/// It is kept in its own file because that file is the only thing Android's
/// backup may copy off this phone (res/xml/backup_rules.xml): after a reinstall
/// the welcome screen can then offer the car back in one tap. Documents,
/// parking and the fuel log are never backed up.
class Recovery {
  /// The code on this phone and the account it was made for.
  static final saved = ValueNotifier<({String code, String user})?>(null);

  /// The owner said they have written the code down.
  static final confirmed = ValueNotifier<bool>(false);
  static const _confirmedKey = 'recovery_confirmed';

  static Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/recovery/code.json');

  static Future<void> load() async {
    if (kIsWeb) return;
    try {
      confirmed.value = (await SharedPreferences.getInstance()).getBool(_confirmedKey) ?? false;
      final f = await _file();
      if (await f.exists()) saved.value = decode(await f.readAsString());
    } catch (e) {
      debugPrint('recovery code unreadable: $e');
    }
  }

  @visibleForTesting
  static ({String code, String user})? decode(String raw) {
    final j = jsonDecode(raw);
    if (j is! Map || j['code'] is! String || j['user'] is! String) return null;
    return (code: j['code'] as String, user: j['user'] as String);
  }

  static Future<void> store(String code, String user) async {
    saved.value = (code: code, user: user);
    if (kIsWeb) return;
    final f = await _file();
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode({'code': code, 'user': user}), flush: true);
  }

  static Future<void> setConfirmed(bool on) async {
    confirmed.value = on;
    await (await SharedPreferences.getInstance()).setBool(_confirmedKey, on);
  }

  static Future<void> clear() async {
    saved.value = null;
    confirmed.value = false;
    if (kIsWeb) return;
    final f = await _file();
    if (await f.exists()) await f.delete();
  }

  static String normalise(String s) => s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  static bool looksValid(String s) => RegExp(r'^[A-HJ-NP-Z2-9]{16}$').hasMatch(normalise(s));

  /// Groups of four, as shown and as people copy it.
  static String pretty(String s) => normalise(s).replaceAllMapped(RegExp(r'.{4}(?=.)'), (m) => '${m[0]}-');
}
