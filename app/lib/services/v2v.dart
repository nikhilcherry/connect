import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import '../data/app_state.dart';
import '../l10n.dart';
import 'steady_fix.dart';
import 'trip_share.dart' show LocationUnavailable, TripShare;
import 'v2v_direct.dart';
import 'v2v_logic.dart';
import 'v2v_radio.dart';
import 'v2v_relay.dart';

/// A running drive: my position out, the cars around me in, about once a second.
///
/// Phones talk over Bluetooth while the cars are near each other, which needs no
/// internet, and through a relay at any distance while there is internet. Both run
/// all the time. (A QR made by the older server-side version still goes through the
/// server; then [offline] is false.) All of it is for awareness
/// (who is where, trouble ahead), not collision avoidance: that needs DriveLink's
/// own radio.
enum PlateCall { mine, calling, connected, noAnswer }

class V2v extends ChangeNotifier {
  V2v._();
  static final instance = V2v._();

  static const _every = Duration(seconds: 1);

  AppState? _state;
  StreamSubscription<Position>? _gps;
  Timer? _timer;
  bool _busy = false;
  int _failures = 0;
  DateTime _notBefore = DateTime(0);
  final _brakes = BrakeDetector();
  String? _lastKey;

  /// Swapped for a stand-in by tests.
  @visibleForTesting
  static V2vRadio Function() newRadio = BleV2vRadio.new;

  static const _kName = 'v2v_car_name', _kPlate = 'v2v_car_plate', _kDemoMap = 'v2v_demo_map', _kDrive = 'v2v_drive';
  V2vDirect? _direct;
  V2vRadio? _radio;

  /// Nothing to do for this QR: it is mine, or that car is connected already.
  bool knows(String code) => _direct != null && (_direct!.code == code || _direct!.linked(code));

  /// This phone can't be heard by the others.
  bool get silent => _direct != null && !online && (_radio?.silent ?? true);

  /// Reaching the others over the internet right now.
  bool get online => _relays.any((r) => r.up);
  List<V2vRelay> _relays = const [];
  void Function(Uint8List)? _heard;
  bool _lookingForRadio = false;
  Timer? _slots;
  IOSink? _log;

  /// The farthest away another car was heard over Bluetooth, this drive.
  double? farthest;

  /// False only on a drive joined through the server; the scanned QR decides it.
  bool offline = true;

  /// How others see this car, on a phone where no car was added yet.
  String carName = '';

  /// The made-up map instead of Google's: chosen, or because there is no key.
  bool demoMap = !Config.googleMaps;

  Future<void> setDemoMap(bool on) async {
    demoMap = on;
    notifyListeners();
    await (await SharedPreferences.getInstance()).setBool(_kDemoMap, on);
  }

  /// My number plate, which other cars' cameras look for.
  String carPlate = '';

  /// A drive that was on when the app was closed; starting again carries it on.
  bool interrupted = false;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    if (running) return;
    offline = true;
    carName = p.getString(_kName) ?? '';
    carPlate = p.getString(_kPlate) ?? '';
    demoMap = !Config.googleMaps || (p.getBool(_kDemoMap) ?? false);
    interrupted = p.containsKey(_kDrive);
    notifyListeners();
  }

  void setOffline(bool on) {
    if (running) return;
    offline = on;
    notifyListeners();
  }

  Future<void> setCarName(String s) async {
    carName = s.trim();
    await (await SharedPreferences.getInstance()).setString(_kName, carName);
  }

  Future<void> setCarPlate(String s) async {
    carPlate = s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    await (await SharedPreferences.getInstance()).setString(_kPlate, carPlate);
  }

  String plateOf(AppState s) => s.vehicle?.regNumber ?? carPlate;

  final _called = <String, DateTime>{};
  final _hungUp = <String, DateTime>{};

  /// The camera has read a number plate: call that car. Harmless for my own
  /// plate, and for a car that is connected or isn't on Connect.
  void sawPlate(String plate) {
    final d = _direct, s = _state, now = DateTime.now();
    if (d == null || s == null || plate == plateOf(s) || d.connectedTo(plate) || d.calling(plate)) return;
    final not = _hungUp[plate];
    if (not != null && now.difference(not) < const Duration(minutes: 5)) return;
    d.call(plate);
    _called[plate] = now;
    _sendNow();
    unawaited(_saveDrive());
    notifyListeners();
  }

  PlateCall? callTo(String plate) {
    final d = _direct;
    if (d == null) return null;
    if (_state != null && plate == plateOf(_state!)) return PlateCall.mine;
    if (d.connectedTo(plate)) return PlateCall.connected;
    if (d.calling(plate)) return PlateCall.calling;
    return _called.containsKey(plate) ? PlateCall.noAnswer : null;
  }

  String _seenAs(AppState s) {
    final v = s.vehicle;
    return v == null ? carName : [?v.colour, v.make, v.model].join(' ');
  }

  bool running = false;
  bool shareOnward = true;
  String? code;
  DateTime? codeUntil;
  Fix? me;
  Hazard? hazard;

  /// Where this phone was last known to be, drive or no drive: what the map opens on.
  Fix? get place => me ?? _here;
  Fix? _here;
  bool _asking = false;
  final _steady = SteadyFix();

  Future<void> askForLocation() async {
    try {
      if (await Geolocator.checkPermission() == LocationPermission.denied) await Geolocator.requestPermission();
    } catch (e) {
      debugPrint('location permission: $e');
    }
  }

  /// Finds this phone without waiting for a drive, and without waiting for GPS,
  /// which may never come indoors: the phone's own idea of where it is will do.
  Future<void> locate() async {
    if (_asking) return;
    _asking = true;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) return;
      if (_here == null) {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) _found(last);
      }
      _found(await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 12))));
    } catch (e) {
      debugPrint('locate: $e');
    } finally {
      _asking = false;
    }
  }

  void _found(Position p) {
    final raw = _fix(p, at: p.timestamp.isAfter(DateTime.now()) ? DateTime.now() : p.timestamp);
    if (_here != null && !raw.at.isAfter(_here!.at)) return;
    final f = _steady.add(raw);
    if (f == null) return;
    _here = f;
    // During a drive this fills in for a GPS that has gone quiet.
    final m = me;
    if (running && DateTime.now().difference(f.at) < const Duration(seconds: 20) && (m == null || DateTime.now().difference(m.at) > const Duration(seconds: 6))) me = f;
    notifyListeners();
  }

  Fix _fix(Position p, {required DateTime at}) {
    final speed = p.speed.isFinite && p.speed > 0 ? p.speed : 0.0;
    return Fix(
      lat: p.latitude, lng: p.longitude, accuracy: p.accuracy, speed: speed,
      // Standing still, GPS heading is noise: keep the last one we trusted.
      heading: speed >= 2 && p.heading >= 0 ? p.heading : me?.heading,
      at: at,
    );
  }
  List<RemoteCar> cars = const [];
  V2vWarning? warning;

  /// True after several seconds without the server, or offline, without any car.
  bool get lost => _direct?.lost(DateTime.now()) ?? _failures >= 3;

  /// Throws [LocationUnavailable] when location is off or refused, and offline
  /// [RadioUnavailable] when Bluetooth is.
  Future<void> start(AppState state) async {
    _state = state;
    if (!await Geolocator.isLocationServiceEnabled()) throw LocationUnavailable();
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) throw LocationUnavailable();
    if (offline) {
      await _startDirect(state);
    } else {
      await newCode();
    }
    running = true;
    // The location plugin keeps one stream, set up by whoever listens first; a
    // running trip share only asks for a fix every 10 s, so go first.
    await TripShare.aroundRestart(_listen);
    _timer = Timer.periodic(_every, (_) => _tick());
    notifyListeners();
  }

  Future<void> _startDirect(AppState state) async {
    final prefs = await SharedPreferences.getInstance(), saved = prefs.getString(_kDrive), name = _seenAs(state);
    V2vDirect? d;
    if (saved != null) d = V2vDirect.resume(jsonDecode(saved) as Map<String, dynamic>, name: name, now: DateTime.now());
    d ??= V2vDirect(name: name);
    final drive = d;
    void heard(Uint8List f, {bool net = false}) {
      if (_direct != drive || !drive.heard(f, DateTime.now(), net: net)) return;
      cars = drive.cars(DateTime.now());
      _look();
    }

    final relays = [for (final u in Config.v2vRelayUrls) V2vRelay(u, rooms: () => drive.rooms, onHeard: (f) => heard(f, net: true))..start()];
    V2vRadio? radio = newRadio();
    try {
      await radio.start(heard);
    } on RadioUnavailable {
      // Carry on over the internet, or wait for either to come back; the screen
      // says so. Only a build without a relay has nothing to wait for.
      radio = null;
      if (relays.isEmpty) rethrow;
    }
    _heard = heard;
    _relays = relays;
    _direct = d
      ..shareOnward = shareOnward
      ..listenAt(plateOf(state));
    _radio = radio;
    code = d.code;
    codeUntil = null;
    farthest = null;
    await _openLog();
    _slots = Timer.periodic(const Duration(milliseconds: 500), (_) => _slot());
    await _saveDrive();
  }

  /// One line a second for each connected car, to see afterwards how far and how
  /// well the link carried. Distances only: no positions, names or codes. Stays on
  /// the phone, in the app's own folder, and each drive replaces the last.
  Future<void> _openLog() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final dir = await getExternalStorageDirectory();
      if (dir == null) return;
      _log = File('${dir.path}/v2v-range.csv').openWrite()..writeln('time,car,metres,position_age_ms,quiet_ms,bluetooth_ms,internet_ms,got,missed,my_kmh,its_kmh,accuracy_m');
    } catch (e) {
      debugPrint('v2v log: $e');
    }
  }

  void _measure(DateTime now) {
    final m = me;
    if (m == null || m.accuracy > 25 || now.difference(m.at) > const Duration(seconds: 2)) return;
    for (final c in cars) {
      final age = c.age(now);
      if (!c.near || !c.located || (c.accuracy ?? 99) > 25 || age! > const Duration(seconds: 2)) continue;
      final away = distanceM(m.lat, m.lng, c.lat!, c.lng!);
      // Farther than Bluetooth can carry is a bad position, not a record.
      if (away < 1500 && away > (farthest ?? 0)) farthest = away;
    }
  }

  void _logLine(V2vDirect d, DateTime now) {
    final log = _log, m = me;
    if (log == null) return;
    for (final q in d.quality(now)) {
      final c = cars.where((c) => c.id == q.id).firstOrNull;
      final away = m == null || c == null || !c.located ? '' : distanceM(m.lat, m.lng, c.lat!, c.lng!).round();
      log.writeln([
        now.toIso8601String(), q.id, away, c?.age(now)?.inMilliseconds ?? '', q.quietMs, q.airMs ?? '', q.netMs ?? '', q.got, q.missed,
        m == null ? '' : (m.speed * 3.6).round(), c?.speed == null ? '' : (c!.speed! * 3.6).round(), m?.accuracy.round() ?? '',
      ].join(','));
    }
  }

  /// Bluetooth that was off when the drive began may be on by now.
  Future<void> _findRadio() async {
    final d = _direct, heard = _heard;
    if (_radio != null || d == null || heard == null || _lookingForRadio) return;
    _lookingForRadio = true;
    final radio = newRadio();
    try {
      await radio.start(heard, ask: false);
      _direct == d ? _radio = radio : await radio.stop();
    } on RadioUnavailable {
      // Still off.
    } finally {
      _lookingForRadio = false;
    }
  }

  Future<void> _saveDrive() async {
    final d = _direct;
    if (d != null) await (await SharedPreferences.getInstance()).setString(_kDrive, jsonEncode(d.toJson()));
  }

  void _slot() {
    final d = _direct, f = me, t = DateTime.now();
    if (d == null) return;
    final braking = _brakes.active(t);
    if (braking != d.braking || hazard != d.hazard) d.hurry();
    d
      // Indoors GPS can go quiet for a while. The age goes along, so an old
      // position is shown as old, and never raises a warning.
      ..me = f != null && t.difference(f.at) < const Duration(seconds: 25) ? f : null
      ..braking = braking
      ..hazard = hazard;
    final out = d.nextOut(t);
    for (final r in _relays) {
      r.tellRooms();
      if (out != null) r.say(out.room, out.frame);
    }
    unawaited(_radio?.say(out?.frame));
  }

  /// A fresh QR code; also applies [shareOnward].
  Future<void> newCode() async {
    if (_direct != null) {
      _direct!.shareOnward = shareOnward;
      return;
    }
    code = await _state!.v2vStart(shareOnward: shareOnward);
    codeUntil = DateTime.now().add(const Duration(minutes: 10));
    notifyListeners();
  }

  Future<void> setShareOnward(bool on) async {
    final was = shareOnward;
    shareOnward = on;
    notifyListeners();
    try {
      await newCode();
    } catch (_) {
      shareOnward = was;
      notifyListeners();
      rethrow;
    }
  }

  /// False for a wrong or expired code.
  Future<bool> join(String code) async {
    final d = _direct;
    if (d != null) {
      if (!d.join(code)) return false;
      _slot();
      // Connected means heard back, not just sent.
      for (var i = 0; i < 60 && _direct == d && !d.linked(code); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (_direct != d) return false;
      if (!d.linked(code)) {
        d.leave(code);
        return false;
      }
      await _saveDrive();
      return true;
    }
    if (!await _state!.v2vJoin(code)) return false;
    unawaited(_tick());
    return true;
  }

  Future<void> disconnect(RemoteCar c) async {
    final d = _direct;
    if (d != null) {
      if (c.plate != null) _hungUp[c.plate!] = DateTime.now(); // the camera may still be looking at it
      d.disconnect(c.id);
      code = d.code;
      cars = d.cars(DateTime.now());
      notifyListeners();
      return _saveDrive();
    }
    await _state!.v2vUnlink(c.id);
    cars = [for (final x in cars) if (x.id != c.id && x.via != c.id) x];
    notifyListeners();
  }

  void setHazard(Hazard? h) {
    hazard = h;
    notifyListeners();
    _sendNow();
  }

  void _sendNow() => _direct != null ? _slot() : unawaited(_tick());

  Future<void> stop() async {
    interrupted = false;
    final direct = _direct != null;
    _end();
    // Also after a drive that ended with the app being closed.
    await (await SharedPreferences.getInstance()).remove(_kDrive);
    if (direct) return;
    try {
      await _state?.v2vStop();
    } catch (e) {
      // Others stop seeing the position after 30 s either way.
      debugPrint('v2v stop: $e');
    }
  }

  void _end() {
    running = false;
    _timer?.cancel();
    _slots?.cancel();
    unawaited(_radio?.stop());
    for (final r in _relays) {
      r.stop();
    }
    _relays = const [];
    _heard = null;
    _radio = null;
    _direct = null;
    unawaited(_log?.close());
    _log = null;
    _gps?.cancel();
    _gps = null;
    me = hazard = warning = code = codeUntil = _lastKey = null;
    cars = const [];
    _failures = 0;
    notifyListeners();
  }

  Future<void> _listen() async {
    await _gps?.cancel();
    final LocationSettings settings = !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(
            accuracy: LocationAccuracy.bestForNavigation,
            intervalDuration: const Duration(seconds: 1),
            foregroundNotificationConfig: ForegroundNotificationConfig(
              notificationTitle: tr('Connected to other cars'),
              notificationText: tr('Cars you connected with can see where you are. Open the app to stop.'),
              enableWakeLock: true,
              setOngoing: true,
            ),
          )
        : const LocationSettings(accuracy: LocationAccuracy.bestForNavigation);
    _gps = Geolocator.getPositionStream(locationSettings: settings).listen((p) {
      final raw = _fix(p, at: DateTime.now()), f = _steady.add(raw);
      if (f == null) return;
      _here = f;
      final was = _brakes.active(f.at);
      me = f;
      // Braking is judged on the speed as read, but only of a car that moves.
      if (_brakes.add(_steady.moving ? raw : f) && !was) _sendNow(); // don't wait for the next second
      _look();
    }, onError: (Object e) => debugPrint('v2v gps: $e'));
  }

  Future<void> _tick() async {
    final now = DateTime.now();
    final d = _direct;
    if (d != null) {
      if (now.difference(d.started) > V2vDirect.maxDrive) return unawaited(stop());
      cars = d.cars(now);
      _measure(now);
      if (now.second % 5 == 0) unawaited(_findRadio());
      if (me == null || now.difference(me!.at) > const Duration(seconds: 6)) unawaited(locate());
      _logLine(d, now);
      return _look();
    }
    if (!running || _busy || now.isBefore(_notBefore)) {
      if (running) _look();
      return;
    }
    _busy = true;
    try {
      final f = me != null && now.difference(me!.at) < const Duration(seconds: 5) ? me : null;
      final rows = await _state!.v2vTick(f, braking: _brakes.active(now), hazard: hazard).timeout(const Duration(seconds: 6));
      if (!running) return;
      if (rows == null) return _end(); // over on the server (12 h, or stopped elsewhere)
      _failures = 0;
      cars = rows;
    } catch (e) {
      debugPrint('v2v tick: $e');
      _failures++;
      _notBefore = DateTime.now().add(Duration(seconds: _failures.clamp(1, 5)));
    } finally {
      _busy = false;
    }
    if (running) _look();
  }

  void _look() {
    warning = worstWarning(me, cars, DateTime.now());
    if (warning != null && warning!.key != _lastKey) {
      HapticFeedback.heavyImpact();
      SystemSound.play(SystemSoundType.alert);
    }
    _lastKey = warning?.key;
    notifyListeners();
  }
}
