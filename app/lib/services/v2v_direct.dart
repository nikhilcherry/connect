import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'v2v_logic.dart';

/// Car to car: what is sent, and who is out there. Plain logic; the frames travel
/// over Bluetooth (v2v_radio.dart) and over the internet (v2v_relay.dart) alike, and
/// whichever copy arrives first counts.
///
/// The QR holds a random code, and the code is the key: whoever scanned it can
/// read and write frames on that link, nobody else can. Frames are Bluetooth
/// advertisements, so there is no connection to lose: a car that comes back
/// into range is simply heard again.
///
/// A number plate works the same way: whoever's camera reads it calls on a link
/// named after the plate, where its owner always listens. A plate is no secret, so
/// the owner answers only a car that is really there: heard over Bluetooth, or
/// within [V2vDirect.plateReach] by GPS. (Someone who knows the plate could still
/// listen in on that link; a proper key exchange has to come before a public release.)
///
///   byte 0      0xC8, a car-to-car frame, version 1
///   1..3        sender, random for each drive
///   4..6        counter, only ever goes up
///   7..22       encrypted, see [_state] and [_name]
///   23..26      HMAC-SHA256 over the rest, cut to 4 bytes
///
/// 27 bytes is all a classic advertisement has room for.
class V2vFrame {
  static const magic = 0xC8, size = 27, _bodyAt = 7, _macAt = 23;

  static Uint8List seal(LinkKey k, int sender, int seq, Uint8List body) {
    assert(body.length == _macAt - _bodyAt);
    final f = Uint8List(size)
      ..[0] = magic
      ..setAll(1, _u24(sender))
      ..setAll(4, _u24(seq));
    f.setAll(_bodyAt, _xor(k, f, body));
    f.setAll(_macAt, _mac(k, f));
    return f;
  }

  /// The body, or null when [f] wasn't made with [k].
  static Uint8List? open(LinkKey k, List<int> f) {
    if (!looksRight(f)) return null;
    final mac = _mac(k, f);
    var diff = 0;
    for (var i = 0; i < 4; i++) {
      diff |= mac[i] ^ f[_macAt + i];
    }
    return diff == 0 ? _xor(k, f, f.sublist(_bodyAt, _macAt)) : null;
  }

  static bool looksRight(List<int> f) => f.length == size && f[0] == magic;
  static int sender(List<int> f) => _r24(f, 1);
  static int seq(List<int> f) => _r24(f, 4);

  static List<int> _mac(LinkKey k, List<int> f) => Hmac(sha256, k.sign).convert(f.sublist(0, _macAt)).bytes.sublist(0, 4);

  // A keystream from sender and counter, which never repeat under one key.
  static Uint8List _xor(LinkKey k, List<int> head, List<int> body) {
    final pad = Hmac(sha256, k.hide).convert(head.sublist(0, _bodyAt)).bytes;
    return Uint8List.fromList([for (var i = 0; i < body.length; i++) body[i] ^ pad[i]]);
  }
}

List<int> _u24(int v) => [v >> 16 & 255, v >> 8 & 255, v & 255];
int _r24(List<int> b, int i) => b[i] << 16 | b[i + 1] << 8 | b[i + 2];

class LinkKey {
  LinkKey(String code)
      : sign = sha256.convert(utf8.encode('connect-v2v-sign-1:$code')).bytes,
        hide = sha256.convert(utf8.encode('connect-v2v-hide-1:$code')).bytes;
  final List<int> sign, hide;
}

/// A car's state as it travels.
class _State {
  const _State({this.lat, this.lng, this.accuracy, this.speed, this.heading, this.braking = false, this.onward = false, this.hazard, this.ageMs = 0, this.owner = false});
  final double? lat, lng, accuracy, speed, heading;
  final bool braking, onward;

  /// Sent on the sender's own link: it is the car the QR or the plate belongs to.
  final bool owner;
  final Hazard? hazard;
  final int ageMs;

  /// This state, at the last position that was known.
  _State at(_State then, Duration since) => _State(
      lat: then.lat, lng: then.lng, accuracy: then.accuracy, speed: then.speed, heading: then.heading,
      braking: braking, onward: onward, hazard: hazard, owner: owner, ageMs: then.ageMs + since.inMilliseconds);

  static const _located = 1, _braking = 2, _onward = 4, _owner = 0x40;

  Uint8List encode(int origin, {bool owner = false}) {
    final d = ByteData(16);
    final on = lat != null && lng != null;
    d.setUint8(0, (on ? _located : 0) | (braking ? _braking : 0) | (onward ? _onward : 0) | (owner ? _owner : 0) | (hazard == null ? 0 : hazard!.index + 1) << 3);
    d
      ..setUint8(1, origin >> 16 & 255)
      ..setUint8(2, origin >> 8 & 255)
      ..setUint8(3, origin & 255);
    if (on) {
      d
        ..setInt32(4, (lat! * 1e7).round())
        ..setInt32(8, (lng! * 1e7).round());
    }
    d
      ..setUint8(12, (accuracy ?? 255).ceil().clamp(0, 255)) // metres
      ..setUint8(13, ((speed ?? 0) * 3).round().clamp(0, 255)) // 1.2 km/h steps, to 306
      ..setUint8(14, heading == null ? 255 : (heading! / 360 * 255).round() % 255)
      ..setUint8(15, (ageMs / 200).round().clamp(0, 255)); // to 51 s
    return d.buffer.asUint8List();
  }

  static _State decode(Uint8List b) {
    final d = ByteData.sublistView(b);
    final f = b[0], on = f & _located != 0, h = f >> 3 & 7;
    return _State(
      lat: on ? d.getInt32(4) / 1e7 : null, lng: on ? d.getInt32(8) / 1e7 : null, accuracy: on ? b[12].toDouble() : null,
      speed: on ? b[13] / 3 : null, heading: b[14] == 255 ? null : b[14] * 360 / 255,
      braking: f & _braking != 0, onward: f & _onward != 0, owner: f & _owner != 0,
      hazard: h == 0 || h > Hazard.values.length ? null : Hazard.values[h - 1], ageMs: b[15] * 200,
    );
  }
}

const _nameFlag = 0x80, _nameChunk = 12, _nameParts = 4;

/// The car's name goes in pieces: 0x80 | part << 2 | (parts - 1), origin, 12 bytes.
Uint8List _encodeName(int origin, List<int> name, int part) {
  final from = part * _nameChunk;
  return Uint8List(16)
    ..[0] = _nameFlag | part << 2 | (_partsOf(name) - 1)
    ..setAll(1, _u24(origin))
    ..setAll(4, name.sublist(from, math.min(from + _nameChunk, name.length)));
}

int _partsOf(List<int> name) => math.max(1, (name.length / _nameChunk).ceil());

/// Cut to what fits without splitting a letter.
List<int> _nameBytes(String s) {
  var t = s.trim();
  while (utf8.encode(t).length > _nameChunk * _nameParts) {
    t = String.fromCharCodes(t.runes.take(t.runes.length - 1));
  }
  return utf8.encode(t);
}

class _Heard {
  _State? state;

  /// When [state] came; hearing only a name doesn't make a position newer.
  DateTime? stateAt;
  String? name;
  final _pieces = <int, List<int>>{};

  void piece(Uint8List b) {
    final parts = (b[0] & 3) + 1, part = b[0] >> 2 & 3;
    if (part >= parts) return;
    _pieces[part] = b.sublist(4);
    if (_pieces.length < parts) return;
    final all = [for (var i = 0; i < parts; i++) ...?_pieces[i]];
    _pieces.clear();
    final s = utf8.decode(all.where((x) => x != 0).toList(), allowMalformed: true).trim();
    if (s.isNotEmpty) name = s;
  }
}

/// A car heard directly, and the cars it told us about.
class _Peer extends _Heard {
  int seq = -1, got = 0, missed = 0;
  late DateTime at;
  DateTime? airAt, netAt;
  final onward = <int, _Heard>{};
}

class _Link {
  _Link(this.code, {required this.mine})
      : key = LinkKey(code),
        room = [for (final b in sha256.convert(utf8.encode('connect-v2v-room-1:$code')).bytes.take(8)) b.toRadixString(16).padLeft(2, '0')].join();
  final String code;

  /// Where the relay passes this link's frames; says nothing about the code.
  final String room;

  /// The number plate this link is named after, if it is.
  String? get plate => code.startsWith('P') ? code.substring(1) : null;

  /// The one my own QR shows. Quiet until somebody has scanned it.
  final bool mine;
  final LinkKey key;
  final peers = <int, _Peer>{};
  final since = DateTime.now();

  /// Somebody is there, or may be about to answer.
  bool awake(DateTime now) => now.difference(since) < const Duration(seconds: 30) || peers.values.any((p) => now.difference(p.at) < const Duration(seconds: 30));
}

typedef V2vOut = ({Uint8List frame, String room});

class V2vDirect {
  V2vDirect({required String name, math.Random? random}) : _rnd = random ?? math.Random.secure(), started = DateTime.now() {
    _id = 1 + _rnd.nextInt(0xFFFFFE);
    _name = _nameBytes(name);
    _links.add(_Link(_newCode(), mine: true));
  }

  /// Carries on a drive after the app was closed, as the same car on the same
  /// links, so nobody has to scan again. Null when [j] isn't a usable drive.
  static V2vDirect? resume(Map<String, dynamic> j, {required String name, required DateTime now}) {
    try {
      final d = V2vDirect(name: name)..started = DateTime.fromMillisecondsSinceEpoch(j['started'] as int);
      final gone = now.difference(d.started), codes = (j['codes'] as List).cast<String>();
      if (gone.isNegative || gone >= maxDrive || codes.isEmpty) return null;
      d
        .._id = j['id'] as int
        // Ahead of anything sent before: nothing sends four frames a second for long.
        .._seq = gone.inSeconds * 4 + 100
        .._links.clear()
        .._links.addAll([for (final (i, c) in codes.indexed) _Link(c, mine: i == 0)])
        .._friends.addAll((j['friends'] as List? ?? const []).cast<int>())
        .._wasUsed = j['used'] == true;
      return d;
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
        'id': _id, 'started': started.millisecondsSinceEpoch, 'used': _wasUsed || _links.any((l) => l.mine && l.plate == null && l.peers.isNotEmpty),
        'codes': [for (final l in _links) if (!(l.mine && l.plate != null)) l.code], 'friends': [..._friends],
      };

  DateTime started;
  static const maxDrive = Duration(hours: 12);
  static const maxCars = 10;
  static const _gone = Duration(seconds: 6), _stale = Duration(seconds: 30),
      /// How long a car that went quiet stays on the map, where it was last known to be.
      _remember = Duration(minutes: 3);
  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  /// How near a car has to be for its reading of my plate to count.
  static const plateReach = 500.0;

  /// Codes made here start with D and have nine characters; the server's have eight.
  static bool isDirect(String code) => code.length == 9 && code.startsWith('D');

  final math.Random _rnd;
  late int _id;
  late final List<int> _name;
  final _links = <_Link>[];
  final _queue = <V2vOut Function()>[];
  int _seq = 0, _fills = 0;

  Fix? me;
  bool braking = false, shareOnward = true;
  Hazard? hazard;

  String get code => _links.firstWhere((l) => l.mine && l.plate == null).code;

  /// Cars that connected by my plate, so they are let back in after a restart
  /// from wherever they are by then.
  final _friends = <int>{}, _blocked = <int>{};

  /// Answers cars whose camera reads [plate], which is mine.
  void listenAt(String plate) {
    _links.removeWhere((l) => l.mine && l.plate != null);
    if (plate.isNotEmpty) _links.add(_Link('P$plate', mine: true));
  }

  /// Calls the car with this plate. It answers if it runs Connect and we are near it.
  void call(String plate) {
    if (_links.any((l) => l.plate == plate)) return;
    final waiting = [for (final l in _links) if (!l.mine && l.plate != null && l.peers.isEmpty) l];
    if (waiting.length >= 3) _links.remove(waiting.first);
    _links.add(_Link('P$plate', mine: false));
    _queue.clear();
  }

  bool connectedTo(String plate) => _links.any((l) => !l.mine && l.plate == plate && l.peers.isNotEmpty);
  bool calling(String plate) => _links.any((l) => !l.mine && l.plate == plate && l.peers.isEmpty);

  bool _reallyThere(Uint8List body, {required bool net}) {
    if (!net) return true;
    if (body[0] & _nameFlag != 0 || _r24(body, 1) != 0) return false;
    final s = _State.decode(body), m = me;
    return m != null && s.lat != null && distanceM(m.lat, m.lng, s.lat!, s.lng!) <= plateReach;
  }

  String _newCode() => 'D${[for (var i = 0; i < 8; i++) _alphabet[_rnd.nextInt(_alphabet.length)]].join()}';

  /// Somebody has scanned my QR before; they may be waiting to hear me again.
  bool _wasUsed = false;

  /// False for my own code.
  bool join(String code) {
    if (code == this.code) return false;
    if (!_links.any((l) => l.code == code)) _links.add(_Link(code, mine: false));
    _queue.clear();
    return true;
  }

  bool linked(String code) => _links.any((l) => l.code == code && l.peers.isNotEmpty);

  void leave(String code) {
    _links.removeWhere((l) => l.code == code && !l.mine);
    _queue.clear();
  }

  /// Ends the link a car is on. Everyone who scanned the same QR shares its
  /// key, so shutting one car out means dropping the link and, if it was mine,
  /// showing a new QR from now on.
  void disconnect(String id) {
    for (final l in [..._links]) {
      if (!l.peers.keys.any((p) => _hex(p) == id)) continue;
      if (l.mine && l.plate != null) {
        // My plate can't be changed, so shut out the one car.
        final gone = l.peers.keys.firstWhere((p) => _hex(p) == id);
        l.peers.remove(gone);
        _friends.remove(gone);
        _blocked.add(gone);
        continue;
      }
      _links.remove(l);
      if (l.mine) {
        _links.insert(0, _Link(_newCode(), mine: true));
        _wasUsed = false;
      }
    }
    _queue.clear();
  }

  /// Something changed that shouldn't wait its turn.
  void hurry() => _queue.clear();

  // ---- sending

  /// The next frame to send, or null when nobody has connected.
  V2vOut? nextOut(DateTime now) {
    if (_queue.isEmpty) _fill(now);
    return _queue.isEmpty ? null : _queue.removeAt(0)();
  }

  Uint8List? next(DateTime now) => nextOut(now)?.frame;

  List<String> get rooms => [for (final l in _links) l.room];

  void _fill(DateTime now) {
    _links.removeWhere((l) => !l.mine && l.plate != null && l.peers.isEmpty && now.difference(l.since) > const Duration(seconds: 20));
    final names = <V2vOut Function()>[];
    final used = [for (final l in _links) if (!l.mine || l.peers.isNotEmpty || _wasUsed && l.plate == null) l];
    // Links left over from pairing before would take turns from the live one:
    // they only get a call now and then, enough to be found again.
    final awake = [for (final l in used) if (l.awake(now)) l];
    for (final l in awake.isEmpty || _fills % 6 == 5 ? used : awake) {
      _queue.add(() => _send(l, _mine().encode(0, owner: l.mine)));
      for (var p = 0; p < _partsOf(_name); p++) {
        names.add(() => _send(l, _encodeName(0, _name, p)));
      }
      // Pass on the cars I hear, to cars that may not hear them.
      for (final from in _links) {
        for (final MapEntry(key: id, value: p) in from.peers.entries) {
          if (!l.peers.keys.any((x) => x != id)) continue;
          if (p.state?.onward != true || p.stateAt == null || now.difference(p.stateAt!) > _gone) continue;
          _queue.add(() {
            final s = p.state!, age = s.ageMs + DateTime.now().difference(p.stateAt!).inMilliseconds;
            return _send(l, _State(lat: s.lat, lng: s.lng, accuracy: s.accuracy, speed: s.speed, heading: s.heading, braking: s.braking, hazard: s.hazard, ageMs: age).encode(id));
          });
          if (p.name != null) {
            final n = _nameBytes(p.name!);
            for (var i = 0; i < _partsOf(n); i++) {
              names.add(() => _send(l, _encodeName(id, n, i)));
            }
          }
        }
      }
    }
    // Names never change, so they get one slot per round, positions the rest.
    if (_queue.isNotEmpty && names.isNotEmpty) _queue.add(names[_fills++ % names.length]);
  }

  _State _mine() {
    final f = me;
    return _State(
      lat: f?.lat, lng: f?.lng, accuracy: f?.accuracy, speed: f?.speed, heading: f?.heading,
      braking: braking, hazard: hazard, onward: shareOnward,
      ageMs: f == null ? 0 : DateTime.now().difference(f.at).inMilliseconds,
    );
  }

  V2vOut _send(_Link l, Uint8List body) => (frame: V2vFrame.seal(l.key, _id, ++_seq, body), room: l.room);

  // ---- hearing

  /// Takes a frame off the air, or off the [net]. True when it brought something new.
  bool heard(List<int> f, DateTime now, {bool net = false}) {
    if (!V2vFrame.looksRight(f)) return false;
    final sender = V2vFrame.sender(f), seq = V2vFrame.seq(f);
    if (sender == _id) return false;
    for (final l in _links) {
      final known = l.peers[sender];
      // The same advert is heard many times, and an old one may be replayed.
      if (known != null && seq <= known.seq) {
        // The other way was quicker, but this way works too.
        if (known.seq - seq < 4 && V2vFrame.open(l.key, f) != null) net ? known.netAt = now : known.airAt = now;
        continue;
      }
      final b = V2vFrame.open(l.key, f);
      if (b == null) continue;
      if (known == null && l.peers.length >= maxCars) return false;
      if (known == null && l.plate != null) {
        if (_blocked.contains(sender)) return false;
        if (l.mine) {
          if (!_friends.contains(sender) && !_reallyThere(b, net: net)) return false;
          _friends.add(sender);
        } else if (b[0] & _nameFlag != 0 || !_State.decode(b).owner) {
          return false; // somebody else who is looking at the same plate
        }
      }
      final p = known ?? (l.peers[sender] = _Peer());
      if (known != null) p.missed += seq - p.seq - 1;
      p
        ..got += 1
        ..seq = seq
        ..at = now;
      net ? p.netAt = now : p.airAt = now;
      final origin = _r24(b, 1);
      if (origin == _id) return false;
      final _Heard about = origin == 0 ? p : p.onward.putIfAbsent(origin, _Heard.new);
      if (b[0] & _nameFlag != 0) {
        about.piece(b);
      } else {
        final fresh = _State.decode(b), had = about.state;
        about
          // Its GPS has gone quiet: what we knew still stands, only older.
          ..state = fresh.lat == null && had?.lat != null ? fresh.at(had!, now.difference(about.stateAt!)) : fresh
          ..stateAt = now;
      }
      p.onward.removeWhere((_, h) => h.stateAt != null && now.difference(h.stateAt!) > _stale);
      if (known == null) _queue.clear(); // answer a new car straight away
      return true;
    }
    return false;
  }

  /// True when every connected car has gone quiet.
  bool lost(DateTime now) {
    final all = [for (final l in _links) ...l.peers.values];
    return all.isNotEmpty && all.every((p) => now.difference(p.at) > _gone);
  }

  /// How well each car is heard, for the range log.
  List<({String id, int got, int missed, int quietMs, int? airMs, int? netMs})> quality(DateTime now) => [
        for (final l in _links)
          for (final MapEntry(key: id, value: p) in l.peers.entries) (id: _hex(id), got: p.got, missed: p.missed, quietMs: now.difference(p.at).inMilliseconds, airMs: _ms(p.airAt, now), netMs: _ms(p.netAt, now)),
      ];

  static int? _ms(DateTime? t, DateTime now) => t == null ? null : now.difference(t).inMilliseconds;
  static bool _recent(DateTime? t, DateTime now) => t != null && now.difference(t) <= _gone;

  List<RemoteCar> cars(DateTime now) {
    final direct = <int, _Peer>{};
    for (final l in _links) {
      for (final MapEntry(:key, :value) in l.peers.entries) {
        if (direct[key] == null || value.at.isAfter(direct[key]!.at)) direct[key] = value;
      }
    }
    final plates = {for (final l in _links) if (!l.mine && l.plate != null) for (final id in l.peers.keys) id: l.plate};
    RemoteCar car(int id, _Heard h, String? via) {
      // Kept with its age for a while, for the map to guess from; then let go.
      final s = h.state != null && now.difference(h.stateAt!) + Duration(milliseconds: h.state!.ageMs) < _remember ? h.state : null;
      return RemoteCar(
        id: _hex(id), car: h.name, plate: plates[id], via: via, lat: s?.lat, lng: s?.lng, accuracy: s?.accuracy, speed: s?.speed, heading: s?.heading,
        braking: s?.braking ?? false, hazard: s?.hazard, ageMs: s?.ageMs, receivedAt: h.stateAt ?? now,
        near: h is _Peer && _recent(h.airAt, now), online: h is _Peer && _recent(h.netAt, now),
      );
    }

    bool quiet(_Peer p) => now.difference(p.at) > _gone;
    // A car that ended its drive and scanned again is a new one to us: drop the old self.
    final live = {for (final p in direct.values) if (!quiet(p)) p.name};
    direct.removeWhere((_, p) => quiet(p) && p.name != null && live.contains(p.name));
    final out = <int, RemoteCar>{for (final MapEntry(:key, :value) in direct.entries) key: car(key, value, null)};
    for (final MapEntry(key: via, value: p) in direct.entries) {
      if (quiet(p)) continue;
      for (final MapEntry(key: id, value: h) in p.onward.entries) {
        if (h.stateAt == null || now.difference(h.stateAt!) > _stale) continue;
        final d = direct[id];
        if (d != null) {
          // Out of my range but another car still hears it: that is the news to show.
          if (quiet(d)) out[id] = car(id, h..name ??= d.name, _hex(via));
        } else {
          final had = out[id];
          if (had == null || h.stateAt!.isAfter(had.receivedAt)) out[id] = car(id, h, _hex(via));
        }
      }
    }
    return out.values.toList();
  }

  static String _hex(int id) => id.toRadixString(16).padLeft(6, '0');
}
