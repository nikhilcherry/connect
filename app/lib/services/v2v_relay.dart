import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Car to car over the internet, for cars too far apart for Bluetooth. Carries the
/// same frames as the radio through relay/relay.py, which can't read them.
class V2vRelay {
  V2vRelay(this.url, {required this.rooms, required this.onHeard});
  final String url;

  /// The links I'm on, asked afresh whenever they may have changed.
  final List<String> Function() rooms;
  final void Function(Uint8List frame) onHeard;

  WebSocket? _ws;
  bool _on = false;
  int _tries = 0;
  String? _told;
  Timer? _retry;
  DateTime? _connected;

  /// Connected right now.
  bool get up => _ws != null;

  void start() {
    _on = true;
    unawaited(_connect());
  }

  Future<void> _connect() async {
    if (!_on || _ws != null) return;
    WebSocket? ws;
    try {
      ws = await WebSocket.connect(url).timeout(const Duration(seconds: 8));
      if (!_on) return unawaited(ws.close());
      // Notices a dead mobile connection within seconds rather than minutes.
      ws.pingInterval = const Duration(seconds: 4);
      _ws = ws;
      _connected = DateTime.now();
      _told = null;
      tellRooms();
      final mine = ws;
      ws.listen((m) {
        if (m is List<int> && m.length == 35) onHeard(Uint8List.fromList(m.sublist(8)));
      }, onError: (Object e) => debugPrint('v2v relay: $e'), onDone: () {
        if (_ws == mine) _ws = null;
        _again();
      }, cancelOnError: false);
    } catch (e) {
      debugPrint('v2v relay: $e');
      _again();
    }
  }

  void _again() {
    if (!_on) return;
    if (_connected != null && DateTime.now().difference(_connected!) > const Duration(seconds: 20)) _tries = 0;
    _connected = null;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: const [1, 2, 3, 5][_tries.clamp(0, 3)]), _connect);
    _tries++;
  }

  void tellRooms() {
    final m = jsonEncode({'rooms': rooms()});
    if (_ws == null || m == _told) return;
    _told = m;
    _ws!.add(m);
  }

  void say(String room, Uint8List frame) {
    if (_ws == null) return;
    tellRooms();
    _ws!.add(Uint8List.fromList([for (var i = 0; i < 16; i += 2) int.parse(room.substring(i, i + 2), radix: 16), ...frame]));
  }

  void stop() {
    _on = false;
    _retry?.cancel();
    final ws = _ws;
    _ws = null;
    unawaited(ws?.close().catchError((Object _) {}));
  }
}
