import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'v2v_direct.dart';

/// Bluetooth is off, refused, or missing.
class RadioUnavailable implements Exception {}

/// Puts car-to-car frames on the air and takes them off it.
abstract class V2vRadio {
  /// Throws [RadioUnavailable]. With [ask], first asks the driver to allow and
  /// turn on Bluetooth; without, just looks whether it is there by now.
  Future<void> start(void Function(Uint8List frame) onHeard, {bool ask = true});

  /// Repeats [frame] about ten times a second until the next one; null for silence.
  Future<void> say(Uint8List? frame);

  /// True when this phone can't be heard: Bluetooth went off, or it refuses to send.
  bool get silent;
  Future<void> stop();
}

class BleV2vRadio implements V2vRadio {
  static const _companyId = 0xFFFF; // Bluetooth SIG's id for experiments

  final _permission = FlutterBlePeripheral();
  static const _beacon = MethodChannel('connect/v2v_beacon'); // V2vBeacon.kt
  int _failed = 0;
  StreamSubscription<List<ScanResult>>? _results;
  StreamSubscription<BluetoothAdapterState>? _adapter;
  Timer? _rescan;
  bool _on = false, _busy = false;

  @override
  Future<void> start(void Function(Uint8List) onHeard, {bool ask = true}) async {
    if (!await FlutterBluePlus.isSupported || !await _permission.isSupported) throw RadioUnavailable();
    if (await (ask ? _permission.requestPermission() : _permission.hasPermission()) != PeripheralBluetoothState.granted) throw RadioUnavailable();
    if (!ask && !await _permission.isBluetoothOn) throw RadioUnavailable();
    try {
      if (!await _permission.isBluetoothOn) await FlutterBluePlus.turnOn();
      _on = true;
      _results = FlutterBluePlus.onScanResults.listen((rs) {
        for (final r in rs) {
          final d = r.advertisementData.manufacturerData[_companyId];
          if (d != null) onHeard(Uint8List.fromList(d));
        }
      }, onError: (Object e) => debugPrint('v2v scan: $e'));
      await _listen();
    } catch (e) {
      debugPrint('v2v radio did not start: $e');
      await stop();
      throw RadioUnavailable();
    }
    // Android quietly demotes a scan that has run for long; a fresh one is not.
    _rescan = Timer.periodic(const Duration(minutes: 5), (_) => unawaited(_again()));
    // Bluetooth switched off and on again during the drive.
    var was = true;
    _adapter = FlutterBluePlus.adapterState.listen((s) {
      final on = s == BluetoothAdapterState.on;
      if (on && !was) unawaited(_again());
      if (s == BluetoothAdapterState.on || s == BluetoothAdapterState.off) was = on;
    });
  }

  Future<void> _listen() => FlutterBluePlus.startScan(
        withMsd: [MsdFilter(_companyId, data: [V2vFrame.magic], mask: [0xFF])],
        continuousUpdates: true,
        // One advert at a time: each new frame comes from a new random address,
        // so a list of "devices" would grow all drive long.
        oneByOne: true,
        androidScanMode: AndroidScanMode.lowLatency,
      );

  Future<void> _again() async {
    if (!_on) return;
    try {
      await FlutterBluePlus.stopScan();
      if (_on) await _listen();
    } catch (e) {
      debugPrint('v2v rescan: $e');
    }
  }

  @override
  bool get silent => _failed >= 3;

  @override
  Future<void> say(Uint8List? frame) async {
    if (!_on || _busy) return;
    _busy = true;
    try {
      if (frame == null) return await _beacon.invokeMethod<void>('stop');
      final problem = await _beacon.invokeMethod<String>('say', {'company': _companyId, 'frame': frame});
      _failed = problem == null ? 0 : _failed + 1;
      if (problem != null) debugPrint('v2v advert: $problem');
    } catch (e) {
      _failed++;
      debugPrint('v2v advert: $e');
    } finally {
      _busy = false;
    }
  }

  @override
  Future<void> stop() async {
    _on = false;
    _rescan?.cancel();
    await _adapter?.cancel();
    await _results?.cancel();
    try {
      await FlutterBluePlus.stopScan();
      await _beacon.invokeMethod<void>('stop');
    } catch (e) {
      debugPrint('v2v radio stop: $e');
    }
  }
}
